describe DailyMailScheduler do
  let!(:user) { create(:user, :with_authentication) }

  before do
    subject.clear!
  end

  after do
    subject.clear!
  end

  describe '.schedule' do
    before do
      subject.schedule [user]
    end

    it { expect(subject.scheduled_users).to eq([user]) }

    context 'when called again for another user' do
      let!(:another) { create(:user, username: 'ANOTHER') }

      before do
        subject.schedule [another]
      end

      it { expect(subject.scheduled_users).to contain_exactly(user, another) }
    end

    context 'when the cache store does not accept the write' do
      before do
        allow(Rails.cache).to receive(:write).and_return(false)
      end

      it { expect { subject.schedule [user] }.to raise_error(DailyMailScheduler::WriteError) }
    end
  end

  describe '.clear!' do
    before do
      subject.schedule [user]
      subject.clear!
    end

    it { expect(subject.scheduled_users).to be_empty }

    it 'should not bring the cleared users back with the next schedule' do
      another = create(:user, username: 'ANOTHER')
      subject.schedule [another]

      expect(subject.scheduled_users).to eq([another])
    end
  end

  describe '.send_mail_to_scheduled_users' do
    let(:io)     { StringIO.new }
    let(:logger) { Logger.new(io) }

    let(:starred_user_data) { {'login' => 'Jeseph', 'avatar_url' => 'http://example.com/icon.png'} }

    around do |example|
      subject.logger, @original = logger, DailyMailScheduler.logger

      example.run

      subject.logger = @original
    end

    context 'When user has stars to be notified' do
      before do
        user.activate!

        allow_any_instance_of(User).to receive(:followings).and_return([starred_user_data['login']])
        stub_star_event! actor: starred_user_data, repo: {name: 'DIO/the-world'}
        stub_repository! 'DIO/the-world', watchers_count: 21

        subject.schedule [user]

        subject.send_mail_to_scheduled_users
      end

      it 'should send mail to scheduled users' do
        mail = ActionMailer::Base.deliveries.first
        expect(mail).not_to be_nil
      end

      it 'should clear schedule' do
        expect(subject.scheduled_users).to be_empty
      end

      it 'should puts log' do
        log = io.string.split("\n").first

        expect(log).to match('Send hot repositories mail to')
        expect(log).to match('USER')
        expect(log).to match(user.email)
      end
    end

    context 'When user has no stars' do
      before do
        user.activate!

        allow_any_instance_of(User).to receive(:followings).and_return([starred_user_data['login']])

        subject.schedule [user]

        subject.send_mail_to_scheduled_users
      end

      it 'should skip mail sending' do
        mail = ActionMailer::Base.deliveries.first
        expect(mail).to be_nil
      end

      it 'should clear schedule' do
        expect(subject.scheduled_users).to be_empty
      end

      it 'should puts log' do
        log = io.string.split("\n").first

        expect(log).to match('Skip sending mail to')
        expect(log).to match('USER')
        expect(log).to match(user.email)
      end
    end

    context 'When the GitHub token is unauthorized' do
      before do
        user.activate!

        allow(subject).to receive(:user_has_starred?).and_raise(GithubGraphql::Unauthorized)

        subject.schedule [user]

        subject.send_mail_to_scheduled_users
      end

      it 'should skip mail sending' do
        mail = ActionMailer::Base.deliveries.first
        expect(mail).to be_nil
      end

      it 'should clear schedule' do
        expect(subject.scheduled_users).to be_empty
      end

      it 'should mark the token as revoked' do
        expect(user.reload).to be_token_revoked
      end

      it 'should puts log' do
        log = io.string.split("\n").first

        expect(log).to match('Because of unauthorized Token')
        expect(log).to match('USER')
      end
    end

    context 'When error occurred' do
      let(:error) { StandardError }

      before do
        allow(subject).to receive(:user_has_starred?).and_raise(error)

        subject.schedule [user]

        subject.send_mail_to_scheduled_users
      end

      it 'should keep schedule' do
        expect(subject.scheduled_users).to eq([user])
      end

      it 'should send mail on the next run' do
        allow(subject).to receive(:user_has_starred?).and_return(true)
        allow_any_instance_of(User).to receive(:followings).and_return([])

        subject.send_mail_to_scheduled_users

        expect(ActionMailer::Base.deliveries.size).to eq(1)
        expect(subject.scheduled_users).to be_empty
      end

      it 'should puts log' do
        log = io.string.split("\n").first

        expect(log).to match(error.name)
      end
    end
  end
end
