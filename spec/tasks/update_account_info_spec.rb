require 'rake'

describe 'update_account_info' do
  let!(:user) { create(:user, :with_authentication, username: 'alice', name: 'Alice', avatar_url: 'https://avatars.example.com/old') }

  let(:http) { instance_double(Net::HTTP) }

  before(:all) do
    Rails.application.load_tasks unless Rake::Task.task_defined?('update_account_info')
  end

  before do
    allow(Net::HTTP).to receive(:start).and_yield(http)
    allow($stdout).to receive(:puts)
  end

  after do
    Rake::Task['update_account_info'].reenable
  end

  def invoke
    Rake::Task['update_account_info'].invoke
  end

  def stub_viewer(login:, name:, avatar_url:)
    body = { 'data' => { 'viewer' => { 'login' => login, 'name' => name, 'avatarUrl' => avatar_url } } }

    allow(http).to receive(:request).and_return(instance_double(Net::HTTPResponse, body: body.to_json))
  end

  it 'updates the account info of each user from GitHub' do
    stub_viewer login: 'alice2', name: 'Alice Liddell', avatar_url: 'https://avatars.example.com/new'

    invoke

    expect(user.reload).to have_attributes(username: 'alice2', name: 'Alice Liddell', avatar_url: 'https://avatars.example.com/new')
  end

  it 'asks GitHub for every user over one connection' do
    create(:user, :with_authentication, username: 'bob')
    stub_viewer login: 'alice', name: 'Alice', avatar_url: 'https://avatars.example.com/old'

    invoke

    expect(Net::HTTP).to have_received(:start).once
    expect(http).to have_received(:request).twice
  end

  it 'marks the token as revoked when GitHub rejects it' do
    unauthorized = Net::HTTPUnauthorized.new('1.1', '401', 'Unauthorized')
    allow(unauthorized).to receive(:body).and_return({ message: 'Bad credentials' }.to_json)
    allow(http).to receive(:request).and_return(unauthorized)

    invoke

    expect(user.reload).to be_token_revoked
    expect(user.username).to eq('alice')
  end

  it 'skips users whose token is known to be revoked' do
    user.revoke_token!
    allow(http).to receive(:request)

    invoke

    expect(http).not_to have_received(:request)
  end

  it 'keeps the account info and goes on when GitHub answers without it' do
    allow(http).to receive(:request).and_return(instance_double(Net::HTTPResponse, body: { 'errors' => [{ 'message' => 'Something went wrong' }] }.to_json))

    expect(Rails.logger).to receive(:error).with(/Something went wrong/)

    invoke

    expect(user.reload).to have_attributes(username: 'alice', name: 'Alice')
  end
end
