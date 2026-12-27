describe 'Feed' do
  let(:user) { create(:user, :with_authentication) }

  it 'answers 401 when GitHub rejects the token of the user' do
    allow_any_instance_of(User).to receive(:followings).and_raise(GithubGraphql::Unauthorized)

    get feed_path(username: user.username, format: 'atom', token: user.feed_token)

    expect(response).to have_http_status(:unauthorized)
    expect(response.body).to be_empty
  end
end
