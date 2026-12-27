feature 'Activity' do
  given!(:user) { create(:user, :with_authentication) }
  given!(:starred_user_data) { {'login' => 'Jeseph', 'avatar_url' => 'http://example.com/joseph.png'} }

  background do
    allow_any_instance_of(User).to receive(:followings).and_return([starred_user_data['login']])

    stub_star_event! actor: starred_user_data, repo: {name: 'DIO/the-world'}
    stub_repository! 'DIO/the-world', watchers_count: 21, language: 'Stand'

    stub_star_event! actor: starred_user_data, repo: {name: 'Jotaro/star-platinum'}
    stub_repository! 'Jotaro/star-platinum', watchers_count: 3, language: 'Stand'

    allow_any_instance_of(User).to receive(:starred_repository_names) {|_, repo_names|
      repo_names.to_set & ['Jotaro/star-platinum']
    }

    login_as user
  end

  scenario 'Daily Hot Repositories' do
    click_link 'Hot repositories'

    expect(page).to have_caption('Daily hot repositories')
    expect(page).to have_link('[News Feed]')
    expect(page).to have_list('DIO/the-world [21]')
    expect(page).to have_link('#Stand')
  end

  scenario 'Repositories the user has starred are marked' do
    click_link 'Hot repositories'

    expect(page).to have_css('.starred_by_me', text: '★ Starred', count: 1)
    expect(page).to have_css('li.repo', text: 'Jotaro/star-platinum [3] #Stand ★ Starred')
    expect(page).to have_css('li.repo', text: 'DIO/the-world [21]') {|li| li.has_no_css?('.starred_by_me') }
  end

  scenario 'Ask the user to sign in again when GitHub rejects their token' do
    allow_any_instance_of(User).to receive(:followings).and_raise(GithubGraphql::Unauthorized)

    click_link 'Hot repositories'

    expect(page).to have_current_path(root_path)
    expect(page).to have_css('#alert', text: 'Please sign in with GitHub again.')
    within('nav') { expect(page).to have_link('Sign in with GitHub') }
  end

  scenario 'News Feed' do
    click_link 'Hot repositories'
    click_link '[News Feed]'

    expect(page.body).to match(%r{\A<\?xml version="1\.0" encoding="UTF-8"\?>})
    expect(page.body).to match('<title>DIO/the-world</title>')
  end

  scenario 'News Feed escapes values embedded in the HTML content' do
    stub_star_event! actor: {login: '<b>actor</b>', avatar_url: 'http://example.com/actor.png'}, repo: {name: 'DIO/za-warudo'}
    stub_repository! 'DIO/za-warudo', watchers_count: 1, language: '<b>lang</b>'
    allow_any_instance_of(User).to receive(:followings).and_return(['<b>actor</b>'])

    visit feed_path(username: user.username, format: 'atom', token: user.feed_token)

    content = Nokogiri::XML(page.body).remove_namespaces!.at_xpath('//entry/content').text
    expect(content).not_to include('<b>')
    expect(content).to include('[&lt;b&gt;lang&lt;/b&gt;]')
    expect(content).to include('&lt;b&gt;actor&lt;/b&gt;')
  end

  scenario 'News Feed shows the avatars of who starred' do
    visit feed_path(username: user.username, format: 'atom', token: user.feed_token)

    content = Nokogiri::XML(page.body).remove_namespaces!.at_xpath('//entry/content').text
    expect(Nokogiri::HTML.fragment(content).at_css('img')['src']).to eq('http://example.com/joseph.png')
    expect(content).to include('Jeseph')
  end

  scenario 'News Feed without a token' do
    visit feed_path(username: user.username, format: 'atom')

    expect(page.status_code).to eq(401)
  end

  scenario 'News Feed with an invalid token' do
    visit feed_path(username: user.username, format: 'atom', token: 'INVALID_TOKEN')

    expect(page.status_code).to eq(401)
  end
end
