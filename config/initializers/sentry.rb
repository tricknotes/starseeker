Sentry.init do |config|
  config.dsn = ENV['SENTRY_DSN']
  config.breadcrumbs_logger = [:active_support_logger, :http_logger]

  # The rake tasks report progress and per-user failures only through
  # Rails.logger, so forward it to Sentry Logs to see them next to errors.
  config.enabled_patches << :logger

  # Traffic is low enough to keep every trace within the quota, and sampling
  # would miss the slow pages that are rarely visited.
  config.traces_sample_rate = 1.0
end
