require 'rake'

describe 'star_events:fetch' do
  let!(:user) { create(:user, :with_authentication, username: 'alice') }

  let(:http) { instance_double(Net::HTTP) }

  before(:all) do
    Rails.application.load_tasks unless Rake::Task.task_defined?('star_events:fetch')
  end

  before do
    allow(Net::HTTP).to receive(:start).and_yield(http)
    allow(StarEvent).to receive(:fetch_and_upsert)

    stub_followings %w(bob)
    user.followings
  end

  after do
    Rake::Task['star_events:fetch'].reenable
  end

  def stub_followings(logins)
    body = {
      'data' => {
        'viewer' => {
          'following' => {
            'nodes'    => logins.map {|login| { 'login' => login } },
            'pageInfo' => { 'hasNextPage' => false, 'endCursor' => nil },
          },
        },
      },
    }

    allow(http).to receive(:request).and_return(instance_double(Net::HTTPResponse, body: body.to_json))
  end

  it 'refreshes the followings of each user and fetches the stars of them' do
    stub_followings %w(carol)

    Rake::Task['star_events:fetch'].invoke

    expect(StarEvent).to have_received(:fetch_and_upsert).with(hash_including(token: 'GITHUB_TOKEN', logins: %w(carol alice)))
    expect(user.followings).to eq(%w(carol))
  end

  it 'marks the token as revoked and keeps the followings when GitHub rejects it' do
    unauthorized = Net::HTTPUnauthorized.new('1.1', '401', 'Unauthorized')
    allow(unauthorized).to receive(:body).and_return({ message: 'Bad credentials' }.to_json)
    allow(http).to receive(:request).and_return(unauthorized)

    Rake::Task['star_events:fetch'].invoke

    expect(StarEvent).not_to have_received(:fetch_and_upsert)
    expect(user.reload).to be_token_revoked
    expect(user.followings).to eq(%w(bob))
  end
end
