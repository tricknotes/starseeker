desc 'Update account info with GitHub GraphQL API'
task :update_account_info => :environment do
  GithubGraphql.connect do |http|
    User.with_valid_token.find_each do |user|
      Rails.logger.info "Fetch user info about %s..." % [user.username]
      begin
        user.attributes = user.fetch_account_info(http)
      rescue GithubGraphql::Unauthorized
        user.revoke_token!
        Rails.logger.warn "User %s is unauthorized." % [user.username]
        next
      rescue => e
        # TODO Notify error to admin
        Rails.logger.error ["#{e.class} #{e.message}:", *e.backtrace.map {|m| '  '+m }].join("\n")
        next
      end

      if user.changed?
        change_detail = user.changes.map {|attribute, (before, after)| '%s: %s -> %s' % [attribute, before, after] }.join(', ')
        Rails.logger.info "User %s changed (%s)." % [user.username, change_detail]
      else
        Rails.logger.info "User %s not changed." % [user.username]
      end

      user.save!
    end
  end
end
