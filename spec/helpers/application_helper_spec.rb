describe ApplicationHelper do
  describe '#github_url' do
    it 'should contains name' do
      expect(github_url('ACTOR')).to eq('https://github.com/ACTOR')
    end
  end

  describe '#image_link_to_github_url' do
    context 'with a User' do
      let(:account) { create(:user) }

      it 'links to the GitHub account page' do
        expect(image_link_to_github_url(account)).to include('https://github.com/USER')
      end

      it 'renders the avatar of the account' do
        expect(image_link_to_github_url(account)).to include(account.avatar_url)
      end
    end

    context 'with a Repository::Owner' do
      let(:account) { Repository::Owner.new(login: 'DIO', avatar_url: 'http://example.com/dio.png') }

      it 'links to the GitHub account page' do
        expect(image_link_to_github_url(account)).to include('https://github.com/DIO')
      end

      it 'renders the avatar of the account' do
        expect(image_link_to_github_url(account)).to include('http://example.com/dio.png')
      end
    end
  end

  describe '#avatar_image_tag' do
    def avatar_src(avatar_url, size)
      account = Repository::Owner.new(login: 'DIO', avatar_url: avatar_url)
      Nokogiri::HTML.fragment(avatar_image_tag(account, size)).at_css('img')[:src]
    end

    it 'asks GitHub for twice the displayed size, keeping the other parameters' do
      expect(avatar_src('https://avatars.githubusercontent.com/u/1?u=abc&v=4', '52x52'))
        .to eq('https://avatars.githubusercontent.com/u/1?s=104&u=abc&v=4')
    end

    it 'asks for a size when the URL has no parameters' do
      expect(avatar_src('https://avatars.githubusercontent.com/u/1', '30x30'))
        .to eq('https://avatars.githubusercontent.com/u/1?s=60')
    end

    it 'leaves URLs of other hosts as they are' do
      expect(avatar_src('https://github.com/DIO.png', '30x30')).to eq('https://github.com/DIO.png')
    end
  end

  describe '#html_title_about_user' do
    context 'when user has username and name' do
      let(:user) { create(:user) }

      it 'should contain username' do
        expect(html_title_about_user(user)).to match('USER')
      end

      it 'should contain name' do
        expect(html_title_about_user(user)).to match('starseeker')
      end
    end

    context 'when user has no name' do
      let(:user) { create(:user, name: nil) }

      it 'should not render placeholder' do
        expect(html_title_about_user(user)).to eq('USER')
      end
    end
  end
end
