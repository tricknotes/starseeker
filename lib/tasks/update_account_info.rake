desc 'Update account info with GitHub GraphQL API'
task :update_account_info => :environment do
  GithubGraphql.connect do |http|
    User.with_valid_token.find_each do |user|
      puts "Fetch user info about \033[36m%s\033[39m..." % [user.username]
      begin
        user.attributes = user.fetch_account_info(http)
      rescue GithubGraphql::Unauthorized
        user.revoke_token!
        puts "User \033[33m%s\033[39m is unauthorized." % [user.username]
        next
      rescue => e
        # TODO Notify error to admin
        $stderr.puts ["#{e.class} #{e.message}:", *e.backtrace.map {|m| '  '+m }].join("\n")
        next
      end

      if user.changed?
        change_detail = user.changes.map {|attribute, (before, after)| '%s: %s -> %s' % [attribute, before, after] }.join(', ')
        puts "User \033[36m%s\033[39m changed (%s)." % [user.username, change_detail]
      else
        puts "User \033[36m%s\033[39m not changed." % [user.username]
      end

      user.save!
    end
  end
end
