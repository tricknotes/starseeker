source 'https://rubygems.org'

ruby '4.0.10'

gem 'rails', '~> 8.1.0'

gem 'haml'
gem 'lograge'
gem 'octokit'
gem 'omniauth'
gem 'omniauth-github'
gem 'omniauth-rails_csrf_protection'
gem 'pg'
gem 'propshaft'
gem 'puma', require: false
gem 'redis'
gem 'roadie-rails'
gem 'sentry-rails'
gem 'sentry-ruby'

group :development do
  gem 'brakeman'
  gem 'debug', groups: %i(test)
  gem 'letter_opener_web'
  gem 'web-console'
end

group :test do
  gem 'capybara'
  gem 'factory_bot_rails'
  gem 'rspec-rails', groups: %i(development)
end

# Installed only where BUNDLE_WITH names it (Dockerfile.production), and loaded
# by config/initializers/opentelemetry.rb when there is somewhere to send to.
group :telemetry, optional: true do
  gem 'opentelemetry-exporter-otlp'
  gem 'opentelemetry-exporter-otlp-logs'
  gem 'opentelemetry-exporter-otlp-metrics'
  gem 'opentelemetry-instrumentation-logger'
  gem 'opentelemetry-instrumentation-net_http'
  gem 'opentelemetry-instrumentation-pg'
  gem 'opentelemetry-instrumentation-rails'
  gem 'opentelemetry-logs-sdk'
  gem 'opentelemetry-metrics-sdk'
  gem 'opentelemetry-sdk'
end
