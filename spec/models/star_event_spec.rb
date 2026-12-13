describe StarEvent do
  describe '.starred_ranking' do
    subject(:ranking) { StarEvent.starred_ranking }

    before do
      stub_repository! 'popular/repo'
      stub_repository! 'newer/repo'

      stub_star_event! actor: {login: 'alice'}, repo: {name: 'popular/repo'}, starred_at: 3.hours.ago
      stub_star_event! actor: {login: 'bob'},   repo: {name: 'popular/repo'}, starred_at: 2.hours.ago
      stub_star_event! actor: {login: 'carol'}, repo: {name: 'newer/repo'},   starred_at: 1.hour.ago
      # No Repository record is stored for this one.
      stub_star_event! actor: {login: 'dave'},  repo: {name: 'unknown/repo'}, starred_at: 30.minutes.ago
    end

    it 'orders repositories by star count, then by recency' do
      expect(ranking.map(&:first)).to eq(['popular/repo', 'newer/repo'])
    end

    it 'excludes events whose repository is not stored yet' do
      expect(ranking.map(&:first)).not_to include('unknown/repo')
    end

    it 'orders the events of each repository newest first' do
      _repo_name, events, _repo = ranking.first

      expect(events.map(&:actor_login)).to eq(%w(bob alice))
    end

    it 'returns the repository of each group' do
      _repo_name, _events, repo = ranking.first

      expect(repo).to eq(Repository.find_by(name: 'popular/repo'))
    end

    it 'does not query the repositories table once per group' do
      queries = 0
      counter = ->(_name, _start, _finish, _id, payload) {
        queries += 1 if payload[:sql].include?('FROM "repositories"') && !payload[:cached]
      }

      ActiveSupport::Notifications.subscribed(counter, 'sql.active_record') do
        StarEvent.starred_ranking
      end

      expect(queries).to be <= 1
    end
  end

  describe '.fetch_and_upsert' do
    subject(:fetch) { StarEvent.fetch_and_upsert(token: token, logins: logins, since: since) }

    let(:token)  { 'test-token' }
    let(:since)  { 2.hours.ago }
    let(:logins) { ['alice'] }

    # ── Net::HTTP mock ──────────────────────────────────────────────────────────
    let(:http) { instance_double(Net::HTTP) }

    before do
      allow(Net::HTTP).to receive(:start).and_yield(http)
    end

    # Stub http to return a GraphQL JSON body.
    def stub_graphql(body)
      response = double(:http_response, body: body.to_json)
      allow(http).to receive(:request).and_return(response)
    end

    # ── GraphQL response builders ───────────────────────────────────────────────
    def graphql_response(data_hash)
      { 'data' => data_hash }
    end

    def starred_repositories_field(edges, has_next_page: false, end_cursor: nil)
      {
        'starredRepositories' => {
          'edges'    => edges,
          'pageInfo' => { 'hasNextPage' => has_next_page, 'endCursor' => end_cursor },
        }
      }
    end

    def edge(repo_name:, starred_at:, private: false, language: nil, stargazers: 10, description: 'A repo')
      owner = repo_name.split('/').first
      {
        'starredAt' => starred_at.iso8601,
        'node'      => {
          'nameWithOwner'   => repo_name,
          'isPrivate'       => private,
          'description'     => description,
          'primaryLanguage' => language ? { 'name' => language } : nil,
          'stargazerCount'  => stargazers,
          'owner'           => { 'login' => owner, 'avatarUrl' => "https://github.com/#{owner}.png" },
        },
      }
    end

    # ── happy path ──────────────────────────────────────────────────────────────
    context 'when a public repo is starred within the since window' do
      let(:starred_at) { 30.minutes.ago }

      before do
        stub_graphql graphql_response(
          'u0' => starred_repositories_field([
            edge(repo_name: 'bob/project', starred_at: starred_at, language: 'Ruby', stargazers: 42),
          ])
        )
      end

      it 'creates a StarEvent record' do
        expect { fetch }.to change { StarEvent.count }.by(1)
      end

      it 'stores the correct actor and timing' do
        fetch
        event = StarEvent.last
        expect(event.actor_login).to eq('alice')
        expect(event.repo_name).to eq('bob/project')
        expect(event.starred_at).to be_within(1.second).of(starred_at)
      end

      it 'creates a Repository record' do
        expect { fetch }.to change { Repository.count }.by(1)
        repo = Repository.find_by(name: 'bob/project')
        expect(repo.language).to eq('Ruby')
        expect(repo.stargazers_count).to eq(42)
      end

      it 'stores the repository owner' do
        fetch
        expect(StarEvent.last.repo_owner).to eq('bob')
        expect(Repository.find_by(name: 'bob/project')).to have_attributes(
          owner_login:      'bob',
          owner_avatar_url: 'https://github.com/bob.png'
        )
      end
    end

    # ── private repo ────────────────────────────────────────────────────────────
    context 'when a repo is private' do
      before do
        stub_graphql graphql_response(
          'u0' => starred_repositories_field([
            edge(repo_name: 'alice/secret', starred_at: 30.minutes.ago, private: true),
          ])
        )
      end

      it 'does not create a StarEvent' do
        expect { fetch }.not_to change { StarEvent.count }
      end

      it 'does not create a Repository' do
        expect { fetch }.not_to change { Repository.count }
      end
    end

    # ── since threshold ─────────────────────────────────────────────────────────
    context 'when a repo was starred before the since threshold' do
      before do
        stub_graphql graphql_response(
          'u0' => starred_repositories_field([
            edge(repo_name: 'bob/old-project', starred_at: 3.hours.ago),
          ])
        )
      end

      it 'does not create a StarEvent' do
        expect { fetch }.not_to change { StarEvent.count }
      end
    end

    # ── mixed edges ─────────────────────────────────────────────────────────────
    context 'when edges contain both recent and old repos' do
      before do
        stub_graphql graphql_response(
          'u0' => starred_repositories_field([
            edge(repo_name: 'bob/recent', starred_at: 30.minutes.ago),
            edge(repo_name: 'bob/old',    starred_at: 3.hours.ago),
          ])
        )
      end

      it 'only upserts the recent star event' do
        fetch
        expect(StarEvent.pluck(:repo_name)).to contain_exactly('bob/recent')
      end
    end

    # ── missing data (org account / NOT_FOUND) ──────────────────────────────────
    context 'when GraphQL returns no data for a login (e.g. org account)' do
      before do
        stub_graphql graphql_response({ 'u0' => nil })
      end

      it 'does not raise and creates no records' do
        expect { fetch }.not_to raise_error
        expect(StarEvent.count).to eq(0)
      end
    end

    # ── multiple logins in one batch ────────────────────────────────────────────
    context 'with two logins in a single batch' do
      let(:logins) { ['alice', 'bob'] }

      before do
        stub_graphql graphql_response(
          'u0' => starred_repositories_field([edge(repo_name: 'carol/x', starred_at: 30.minutes.ago)]),
          'u1' => starred_repositories_field([edge(repo_name: 'carol/y', starred_at: 20.minutes.ago)]),
        )
      end

      it 'creates star events for each login' do
        fetch
        expect(StarEvent.pluck(:actor_login)).to contain_exactly('alice', 'bob')
      end

      it 'sends exactly one GraphQL HTTP request for the batch' do
        fetch
        expect(http).to have_received(:request).once
      end
    end

    # ── next pages when hasNextPage ─────────────────────────────────────────────
    context 'when GraphQL reports hasNextPage (more starred repos than GRAPHQL_PAGE_SIZE)' do
      let(:requests) { [] }

      def stub_graphql_pages(*bodies)
        allow(http).to receive(:request) {|request|
          requests << JSON.parse(request.body)['query']
          double(:http_response, body: bodies.shift.to_json)
        }
      end

      def next_page(edges, end_cursor: nil)
        { 'data' => { 'user' => starred_repositories_field(edges, has_next_page: !end_cursor.nil?, end_cursor: end_cursor) } }
      end

      before do
        stub_graphql_pages(
          graphql_response(
            'u0' => starred_repositories_field(
              [edge(repo_name: 'bob/first', starred_at: 30.minutes.ago)],
              has_next_page: true, end_cursor: 'c1'
            )
          ),
          next_page([edge(repo_name: 'bob/second', starred_at: 40.minutes.ago)], end_cursor: 'c2'),
          next_page([edge(repo_name: 'bob/third', starred_at: 50.minutes.ago, language: 'Ruby', stargazers: 5)])
        )
      end

      it 'fetches the next pages of that login after the cursor of the previous one' do
        fetch

        expect(requests.size).to eq(3)
        expect(requests[1]).to include('user(login: "alice")', 'after: "c1"', "first: #{StarEvent::GRAPHQL_NEXT_PAGE_SIZE}")
        expect(requests[2]).to include('after: "c2"')
      end

      it 'persists star events from every page' do
        fetch

        expect(StarEvent.pluck(:repo_name)).to contain_exactly('bob/first', 'bob/second', 'bob/third')
      end

      it 'persists the repository attributes of the next pages' do
        fetch

        expect(Repository.find_by(name: 'bob/third')).to have_attributes(
          language:         'Ruby',
          stargazers_count: 5,
          owner_login:      'bob',
          owner_avatar_url: 'https://github.com/bob.png'
        )
      end

      context 'when a next page reaches the since threshold' do
        before do
          stub_graphql_pages(
            graphql_response(
              'u0' => starred_repositories_field(
                [edge(repo_name: 'bob/first', starred_at: 30.minutes.ago)],
                has_next_page: true, end_cursor: 'c1'
              )
            ),
            next_page([
              edge(repo_name: 'bob/second', starred_at: 40.minutes.ago),
              edge(repo_name: 'bob/old',    starred_at: 3.hours.ago),
            ], end_cursor: 'c2')
          )
        end

        it 'stops there' do
          fetch

          expect(requests.size).to eq(2)
          expect(StarEvent.pluck(:repo_name)).to contain_exactly('bob/first', 'bob/second')
        end
      end

      context 'when a next page has a private repo' do
        before do
          stub_graphql_pages(
            graphql_response(
              'u0' => starred_repositories_field(
                [edge(repo_name: 'bob/first', starred_at: 30.minutes.ago)],
                has_next_page: true, end_cursor: 'c1'
              )
            ),
            next_page([edge(repo_name: 'bob/secret', starred_at: 1.hour.ago, private: true)])
          )
        end

        it 'does not persist the private repo' do
          fetch

          expect(StarEvent.pluck(:repo_name)).to contain_exactly('bob/first')
        end
      end

      context 'when GitHub answers a next page with errors' do
        before do
          stub_graphql_pages(
            graphql_response(
              'u0' => starred_repositories_field(
                [edge(repo_name: 'bob/first', starred_at: 30.minutes.ago)],
                has_next_page: true, end_cursor: 'c1'
              )
            ),
            { 'errors' => [{ 'message' => 'Something went wrong' }] }
          )
        end

        it 'keeps what was fetched and gives up on that login' do
          expect { fetch }.not_to raise_error

          expect(requests.size).to eq(2)
          expect(StarEvent.pluck(:repo_name)).to contain_exactly('bob/first')
        end
      end
    end

    # ── idempotency ─────────────────────────────────────────────────────────────
    context 'when the same star event is fetched twice' do
      before do
        stub_graphql graphql_response(
          'u0' => starred_repositories_field([
            edge(repo_name: 'bob/project', starred_at: 30.minutes.ago),
          ])
        )
      end

      it 'does not create duplicate records' do
        fetch
        expect { fetch }.not_to change { StarEvent.count }
      end
    end
  end

  describe '#actor' do
    subject(:actor) do
      StarEvent.new(
        actor_login: 'DIO',
        actor_avatar_url: 'http://example.com/dio.png'
      ).actor
    end

    it { expect(actor.login).to eq('DIO') }
    it { expect(actor.avatar_url).to eq('http://example.com/dio.png') }
  end
end
