class User < ApplicationRecord
  MAX_FOLLOWER_PAGE_COUNT = 50
  FOLLOWING_PAGE_SIZE = 100

  # How far back the "daily" and "recent" listings look.
  DAILY_TERM  = 1.day
  RECENT_TERM = 7.days

  # Repositories asked about per GraphQL query in #starred_repository_names.
  # GitHub charges one point per repository node, so this stays far from the
  # per-query limit.
  STARRED_QUERY_BATCH_SIZE = 100

  # #starred_repository_names runs while a page is being served, so GitHub is
  # given only a few seconds before the local star events are used instead.
  # The defaults of GithubGraphql.connect are sized for the batch fetch job.
  STARRED_QUERY_TIMEOUTS = { open_timeout: 3, read_timeout: 5 }.freeze

  # How long followings stay in the cache. star_events:fetch stores them again
  # on every run, so this only matters once that stops for a user, e.g. when
  # the token got revoked.
  FOLLOWINGS_EXPIRY = 1.day

  ACCOUNT_INFO_QUERY = 'query { viewer { login name avatarUrl } }'

  # GitHub answers 401 for a token the user revoked and for one whose account
  # was deleted. Neither recovers on its own, so such users are left out of
  # every batch job until they log in again.
  scope :with_valid_token, -> { where(token_revoked_at: nil) }
  scope :email_sendables, -> { with_valid_token.where(subscribe: true, activation_state: 'active') }
  scope :newly, -> { order(created_at: :desc) }
  scope :randomly, -> { order(Arel.sql('RANDOM()')) }

  has_many :authentications, dependent: :destroy
  accepts_nested_attributes_for :authentications

  before_save do
    if self.email_changed?
      self.activation_state = nil
      # The token mailed to the previous address must not verify the new one.
      self.activation_token = generate_token
    end
    unless self.active?
      self.activation_token ||= generate_token
    end

    self.feed_token ||= generate_token
  end

  class << self
    def find_or_fetch_by_username(username)
      find_by(username: username) || User.new {|user|
        github_user = Settings.github_client.user(username)
        user.username = github_user.login
        user.avatar_url = github_user.avatar_url
      }
    end

    def find_by_uid(uid)
      auth = Authentication.find_by(uid: uid, provider: :github)

      return unless auth

      auth.user
    end
  end

  # GitHub's own naming for a username, so that a User duck-types with
  # Repository::Owner wherever a GitHub account is rendered.
  # (Not `alias_method`: `username` is a lazily generated attribute method and
  # is not defined yet while this class body is evaluated.)
  def login
    username
  end

  def access_token
    @access_token ||= authentications.find_by(provider: :github)&.token
  end

  def token_revoked?
    token_revoked_at.present?
  end

  def revoke_token!
    update!(token_revoked_at: Time.current) unless token_revoked?
  end

  def renew_token!(token)
    transaction do
      authentications.find_by!(provider: :github).update!(token: token)
      update!(token_revoked_at: nil)
    end

    @access_token = nil
  end

  def email_sendable?
    email.present? && subscribe
  end

  def active?
    'active' == activation_state
  end

  def activate!
    update!(
      activation_token: nil,
      activation_state: 'active'
    )
  end

  def star_events_by_followings_with_me
    StarEvent.by(followings + [username])
  end

  # Repositories starred by the people this user follows (and by the user).
  def daily_star_events_by_followings
    star_events_by_followings_with_me.latest(DAILY_TERM.ago)
  end

  # Repositories this user starred recently.
  def recent_star_events
    StarEvent.by(username).latest(RECENT_TERM.ago).newly
  end

  # This user's own repositories that were starred recently by someone.
  def recent_star_events_on_my_repositories
    StarEvent.owner(username).latest(RECENT_TERM.ago).newly
  end

  # Names of the given repositories that this user has starred, as a Set.
  #
  # GitHub is asked (viewerHasStarred) so that a star put on a repository long
  # ago is found too; the star events kept locally only go back a few days.
  # When GitHub cannot be asked (no token, a revoked token, a network error)
  # those local events are used instead, so the answer degrades to "starred
  # recently" rather than breaking the page.
  def starred_repository_names(repo_names)
    repo_names = repo_names.uniq
    return Set.new if repo_names.empty?

    return locally_starred_repository_names(repo_names) if !access_token || token_revoked?

    starred = Set.new

    GithubGraphql.connect(**STARRED_QUERY_TIMEOUTS) do |http|
      repo_names.each_slice(STARRED_QUERY_BATCH_SIZE) do |batch|
        result = GithubGraphql.execute(http, access_token, starred_query_for(batch))

        # A bad token gives a body without "data" at all, unlike a repository
        # that no longer exists, which only nulls its own alias.
        raise GithubGraphql::Error, result['message'] unless result.key?('data')

        batch.each_with_index do |repo_name, idx|
          starred << repo_name if result.dig('data', "r#{idx}", 'viewerHasStarred')
        end
      end
    end

    starred
  rescue GithubGraphql::Error, *GithubGraphql::CONNECTION_ERRORS => e
    Rails.logger.warn "[starred_repository_names] @#{username}: #{e.class}: #{e.message} - falling back to local star events"
    locally_starred_repository_names(repo_names)
  end

  # Logins of the people this user follows.
  #
  # The list is read from the cache, so that pages, feeds and mails are built
  # without a request to GitHub however many people the user follows.
  # star_events:fetch refreshes it on every run, right before it fetches the
  # stars of those people, so it is as fresh as the star events shown with it.
  #
  # GitHub is asked from here only when the cache has no list, e.g. for a user
  # that job has not visited yet.
  def followings(refresh: false)
    Rails.cache.fetch("users/#{id}/followings", expires_in: FOLLOWINGS_EXPIRY, force: refresh) { fetch_followings }
  end

  # The login, name and avatar URL that GitHub has for this user now, as
  # attributes of User. The avatar URL from GraphQL carries a `u=` parameter
  # that the one OmniAuth gives at login does not; both point at the same
  # image.
  def fetch_account_info(http)
    result = GithubGraphql.execute(http, access_token, ACCOUNT_INFO_QUERY)
    viewer = result.dig('data', 'viewer')
    raise GithubGraphql::Error, (result['errors'] || result['message']).inspect unless viewer

    { username: viewer['login'], name: viewer['name'], avatar_url: viewer['avatarUrl'] }
  end

  private

  def starred_query_for(repo_names)
    fields = repo_names.each_with_index.map {|repo_name, idx|
      owner, name = repo_name.split('/', 2)
      "r#{idx}: repository(owner: #{owner.to_json}, name: #{name.to_json}) { viewerHasStarred }"
    }

    "query {\n#{fields.join("\n")}\n}"
  end

  def locally_starred_repository_names(repo_names)
    StarEvent.by(username).where(repo_name: repo_names).pluck(:repo_name).to_set
  end

  # GraphQL rather than the REST API: a REST page of 100 accounts becomes
  # Sawyer::Resource objects of about 2 MB, against a few KB of logins here.
  # The pages are then fetched one after another, since each needs the cursor
  # of the previous one; star_events:fetch sends far more requests for the
  # stars of these accounts than for the accounts themselves.
  def fetch_followings
    logins = []
    cursor = nil

    GithubGraphql.connect do |http|
      MAX_FOLLOWER_PAGE_COUNT.times do
        result    = GithubGraphql.execute(http, access_token, following_query_after(cursor))
        following = result.dig('data', 'viewer', 'following')
        raise GithubGraphql::Error, (result['errors'] || result['message']).inspect unless following

        logins.concat(following['nodes'].filter_map {|node| node&.dig('login') })

        page_info = following['pageInfo']
        break unless page_info['hasNextPage']

        cursor = page_info['endCursor']
      end
    end

    logins
  end

  def following_query_after(cursor)
    <<~GQL
      query {
        viewer {
          following(first: #{FOLLOWING_PAGE_SIZE}#{", after: #{cursor.to_json}" if cursor}) {
            nodes { login }
            pageInfo { hasNextPage endCursor }
          }
        }
      }
    GQL
  end

  def generate_token
    OpenSSL::Random.random_bytes(16).unpack("H*").first
  end
end
