feature 'Root page' do
  context 'Without signin' do
    scenario 'Visit root page' do
      visit root_path

      expect(page).to have_css('#catch-phrase', text: 'Seek your following\'s stars!')
      expect(page).to have_link('Sign in with GitHub')
    end

    scenario 'Offer the site image to whoever shares the page' do
      visit root_path

      og_image = page.find('meta[property="og:image"]', visible: false)[:content]
      expect(og_image).to match(%r{\Ahttp://www\.example\.com/assets/og-image-\h+\.png\z})
    end

    scenario 'Lay the page out at the width of the device' do
      visit root_path

      viewport = page.find('meta[name="viewport"]', visible: false)[:content]
      expect(viewport).to eq('width=device-width, initial-scale=1')
    end

    scenario 'Send a content security policy' do
      visit root_path

      policy = page.response_headers['Content-Security-Policy']
      expect(policy).to include("script-src 'self' https://static.cloudflareinsights.com")
      expect(policy).to include("style-src 'self'")
      expect(policy).to include("frame-ancestors 'none'")
    end
  end

  context 'With signin' do
    given!(:user) { create(:user, :with_authentication) }

    background do
      login_as(user)
    end

    scenario 'Visit root page' do
      visit root_path

      expect(page).to have_link('Logout')
      expect(page).to have_link('Let\'s go on a journey to seek for your stars!')
    end

    scenario 'Logout' do
      click_link 'Logout'

      expect(page).to have_flash('Logged out.')
    end
  end

  context 'Without account' do
    given!(:user) { create(:user, :with_authentication, email: nil) }

    background do
      stub_login!(user)
    end

    scenario 'Signup' do
      visit root_path
      within('nav') do
        click_link 'Sign in with GitHub'
      end

      expect(page).to have_flash('Please setup your email.')
      expect(page).to have_caption('Editing your email')
    end
  end
end

feature 'Members list in root page' do
  given!(:user) { create(:user) }

  context 'With email sendable user' do
    background do
      user.activate!
    end

    scenario 'Page has link to member' do
      visit root_path
      within('#members') do
        expect(page).to have_css('img[title=USER]')
      end
    end
  end

  context 'Without email sendable user' do
    scenario 'Page has no link to no-member' do
      visit root_path
      within('#members') do
        expect(page).to have_no_css('img[title=USER]')
      end
    end
  end
end
