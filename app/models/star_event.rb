class StarEvent < ApplicationRecord
  belongs_to :repository, primary_key: :name, foreign_key: :repo_name, optional: true

  scope :latest, ->(from) { where('starred_at >= ?', from) }
  scope :newly,  -> { order(starred_at: :desc) }
  scope :by,    ->(logins) { where(actor_login: logins) }
  scope :owner, ->(login) { where(repo_owner: login) }

  class << self
    # Group events by repository and order them by popularity.
    #
    # Returns an array of [repo_name, events, repository] tuples, where +events+
    # is ordered newest first.  Events whose repository is not stored yet are
    # excluded by the join, so every tuple has a repository.
    #
    # (actor_login, repo_name) is unique at the database level, so an actor
    # never appears twice within a group.
    def starred_ranking
      joins(:repository).includes(:repository).newly.to_a
        .group_by(&:repo_name)
        .sort_by {|_, events| [-events.count, -events.first.starred_at.to_i] }
        .map {|repo_name, events| [repo_name, events, events.first.repository] }
    end

    def each_with_repo
      includes(:repository).newly.each do |star_event|
        yield star_event, star_event.repository if star_event.repository
      end
    end
  end

  # The GitHub account that starred the repository.
  # Duck-types with Repository#owner and User so that view helpers can take
  # either of them.
  def actor
    Repository::Owner.new(login: actor_login, avatar_url: actor_avatar_url)
  end

  concerning :Fetchable do
    FETCH_CONCURRENCY = ENV.fetch('FETCH_CONCURRENCY', 5).to_i
    # Keep batches small enough to stay within GitHub's per-query resource
    # limit.  20 users × 30 repos × nested fields (owner, primaryLanguage)
    # routinely triggers RESOURCE_LIMITS_EXCEEDED;
    GRAPHQL_BATCH_SIZE = ENV.fetch('GRAPHQL_BATCH_SIZE', 5).to_i
    GRAPHQL_PAGE_SIZE = ENV.fetch('GRAPHQL_PAGE_SIZE', 10).to_i
    # The pages after the first are asked for one login at a time, so they can
    # be as large as GitHub allows.
    GRAPHQL_NEXT_PAGE_SIZE = 100

    STARRED_REPOSITORY_FIELDS = <<~GQL
      edges {
        starredAt
        node {
          nameWithOwner
          isPrivate
          description
          primaryLanguage { name }
          stargazerCount
          owner { login avatarUrl }
        }
      }
      pageInfo { hasNextPage endCursor }
    GQL

    # One starred repository, as parsed from a GraphQL StarredRepositoryEdge.
    StarredRepository = Data.define(
      :starred_at,
      :private,
      :name,
      :description,
      :language,
      :stargazers_count,
      :owner_login,
      :owner_avatar_url
    ) do
      def self.from_graphql_edge(edge)
        node = edge['node']

        new(
          starred_at:       Time.parse(edge['starredAt']),
          private:          node['isPrivate'],
          name:             node['nameWithOwner'],
          description:      node['description'],
          language:         node.dig('primaryLanguage', 'name'),
          stargazers_count: node['stargazerCount'],
          owner_login:      node.dig('owner', 'login'),
          owner_avatar_url: node.dig('owner', 'avatarUrl'),
        )
      end

    end

    class_methods do
      # Fetch star events using the GitHub GraphQL API.
      #
      # Batches multiple logins into a single HTTP request (GRAPHQL_BATCH_SIZE
      # users per call) using GraphQL field aliases.  This reduces the number of
      # HTTP round-trips from N_logins to N_logins/GRAPHQL_BATCH_SIZE.
      #
      # When a user has more starred repos than GRAPHQL_PAGE_SIZE within the
      # lookback window, the rest are fetched page by page for that user alone,
      # keeping the batched first pages small.
      def fetch_and_upsert(token:, logins:, since:, debug: false)
        total = logins.size
        processed = 0
        next_pages = {}

        Rails.logger.info "[graphql] start: #{total} logins, batch_size=#{GRAPHQL_BATCH_SIZE}, page_size=#{GRAPHQL_PAGE_SIZE}, since=#{since}" if debug

        # Open a single persistent HTTPS connection for all requests, sent
        # serially.
        GithubGraphql.connect do |http|

          logins.each_slice(GRAPHQL_BATCH_SIZE) do |batch|
            processed += batch.size
            Rails.logger.info "[graphql] batch (#{processed}/#{total}): #{batch.size} logins" if debug

            started_at = Time.current
            result = execute_graphql_starred_batch(http, token, batch)
            elapsed = (Time.current - started_at).round(2)
            Rails.logger.info "[graphql] batch HTTP call took #{elapsed}s" if debug

            if (errors = result['errors'])
              Rails.logger.error "[graphql] top-level errors: #{errors.inspect}"
            end

            batch.each_with_index do |login, idx|
              starred_repositories = result.dig('data', "u#{idx}", 'starredRepositories')
              unless starred_repositories
                Rails.logger.warn "[graphql] no data for @#{login} (u#{idx})" if debug
                next
              end

              cursor = upsert_starred_page(login, starred_repositories, since, debug)
              if cursor
                Rails.logger.info "[graphql] @#{login} has more pages – queued" if debug
                next_pages[login] = cursor
              end
            end

            GC.compact
          end

          if next_pages.any?
            Rails.logger.info "[graphql] next pages for #{next_pages.size} logins" if debug
            next_pages.each_with_index do |(login, cursor), idx|
              fetch_next_pages(http, token, login, cursor, since, debug)
              GC.compact if (idx + 1) % FETCH_CONCURRENCY == 0
            end
          end
        end

        Rails.logger.info "[graphql] done" if debug
      end

      private

      # Store one page of a StarredRepositoryConnection. Returns the cursor to
      # fetch the next page from, or nil when the rest is older than `since`
      # or there is no more.
      def upsert_starred_page(login, starred_repositories, since, debug)
        edges = starred_repositories['edges'] || []

        star_events, repos, done = build_upsert_rows(
          login:                login,
          starred_repositories: edges.lazy.map {|edge| StarredRepository.from_graphql_edge(edge) },
          since:                since,
          debug:                debug
        )

        upsert_events(star_events, debug)        unless star_events.empty?
        upsert_repositories(repos.values, debug) unless repos.empty?

        page_info = starred_repositories['pageInfo'] || {}
        page_info['endCursor'] if !done && page_info['hasNextPage']
      end

      def fetch_next_pages(http, token, login, cursor, since, debug)
        while cursor
          Rails.logger.info "[graphql] @#{login} fetching the page after #{cursor}" if debug

          result = GithubGraphql.execute(http, token, <<~GQL)
            query {
              user(login: #{login.to_json}) {
                starredRepositories(first: #{GRAPHQL_NEXT_PAGE_SIZE}, after: #{cursor.to_json}, orderBy: {field: STARRED_AT, direction: DESC}) {
                  #{STARRED_REPOSITORY_FIELDS}
                }
              }
            }
          GQL

          starred_repositories = result.dig('data', 'user', 'starredRepositories')
          unless starred_repositories
            Rails.logger.error "[graphql] @#{login} next page failed: #{(result['errors'] || result['message']).inspect}"
            break
          end

          cursor = upsert_starred_page(login, starred_repositories, since, debug)
        end
      end

      # Turn starred repositories into the rows expected by upsert_events /
      # upsert_repositories.
      #
      # Returns [star_events_array, repos_hash, done_boolean].
      # done is true once a repository older than `since` is reached; the list
      # is ordered newest first, so nothing behind it is relevant.  Callers
      # pass a lazy enumerator so that nothing past that point is parsed.
      def build_upsert_rows(login:, starred_repositories:, since:, debug:)
        actor_avatar_url = "https://github.com/#{login}.png"
        star_events = []
        repos       = {}
        done        = false

        starred_repositories.each do |starred|
          if starred.starred_at < since
            Rails.logger.info "[graphql] @#{login} reached since (#{starred.name} starred_at=#{starred.starred_at}), stopping" if debug
            done = true
            break
          end

          if starred.private
            Rails.logger.info "[graphql] @#{login} skipping private repo #{starred.name}" if debug
            next
          end

          Rails.logger.info "[graphql] @#{login} +#{starred.name} (starred_at=#{starred.starred_at})" if debug

          star_events << {
            actor_login:      login,
            actor_avatar_url: actor_avatar_url,
            repo_name:        starred.name,
            repo_owner:       starred.owner_login,
            starred_at:       starred.starred_at,
          }
          repos[starred.name] ||= {
            name:             starred.name,
            description:      starred.description,
            language:         starred.language,
            stargazers_count: starred.stargazers_count,
            owner_login:      starred.owner_login,
            owner_avatar_url: starred.owner_avatar_url,
          }
        end

        [star_events, repos, done]
      end

      # Execute a single batched GraphQL query that fetches the first page of
      # starred repos for every login in the slice.
      # http must be an already-open Net::HTTP connection to api.github.com.
      def execute_graphql_starred_batch(http, token, logins)
        aliases_str = logins.each_with_index.map do |login, idx|
          # Aliases must be valid GraphQL identifiers; use positional u0…uN.
          <<~GQL
            u#{idx}: user(login: #{login.to_json}) {
              starredRepositories(first: #{GRAPHQL_PAGE_SIZE}, orderBy: {field: STARRED_AT, direction: DESC}) {
                #{STARRED_REPOSITORY_FIELDS}
              }
            }
          GQL
        end.join

        GithubGraphql.execute(http, token, "query {\n#{aliases_str}}")
      end

      def upsert_events(star_events, debug)
        Rails.logger.info "[upsert_events] upserting #{star_events.size} star_events" if debug
        upsert_all(star_events, unique_by: [:actor_login, :repo_name])
        Rails.logger.info "[upsert_events] done" if debug
      end

      def upsert_repositories(repos, debug)
        Rails.logger.info "[upsert_repositories] upserting #{repos.size} repositories" if debug
        Repository.upsert_all(repos, unique_by: :name)
        Rails.logger.info "[upsert_repositories] done" if debug
      end
    end
  end
end
