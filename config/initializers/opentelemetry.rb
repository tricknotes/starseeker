# Sends traces, logs and metrics over OTLP. The destination, credentials and
# service name come from the standard OpenTelemetry environment variables:
# https://opentelemetry.io/docs/languages/sdk-configuration/otlp-exporter/
# Only Puma sends them. One-off commands and the scheduled tasks run in
# containers that koroku does not link to the collector.
if ENV['OTEL_EXPORTER_OTLP_ENDPOINT'].present? && defined?(Puma) && Puma.cli_config
  Bundler.require(:telemetry)

  otel_logger = Logger.new(STDOUT, level: :warn, formatter: JsonLogFormatter.new)

  # The JSON line would arrive as one string in the body. As attributes, its
  # fields can be searched and aggregated.
  log_fields = OpenTelemetry::SDK::Logs::LogRecordProcessor.new
  log_fields.define_singleton_method(:on_emit) do |record, _context|
    fields = JSON.parse(record.body)
    next unless fields.is_a?(Hash)

    record.body = fields.delete('message')
    # Attributes hold no nested values, and the record has its own time and level.
    record.attributes = fields.except('timestamp', 'level').transform_values do |value|
      value.is_a?(Enumerable) ? value.to_json : value
    end
  rescue JSON::ParserError
    # A line from a logger without JsonLogFormatter is sent as it is.
  end

  OpenTelemetry::SDK.configure do |config|
    config.logger = otel_logger
    config.use_all('OpenTelemetry::Instrumentation::Rack' => { untraced_endpoints: ['/up'] })
    # Adding a processor replaces the default one, which does the sending.
    config.add_log_record_processor(log_fields)
    config.add_log_record_processor(
      OpenTelemetry::SDK::Logs::Export::BatchLogRecordProcessor.new(OpenTelemetry::Exporter::OTLP::Logs::LogsExporter.new)
    )
  end

  # Sending the log of a failed export would fail again, for as long as the
  # collector is unreachable.
  otel_logger.skip_otel_emit = true

  # Rack records the query string as it arrives. Action Pack applies
  # filter_parameters to it, but only for requests that reach a controller, which
  # a failed login and a 404 do not.
  query_filter = OpenTelemetry::SDK::Trace::SpanProcessor.new
  query_filter.define_singleton_method(:on_start) do |span, _parent_context|
    next unless (query = span.attributes['url.query'])

    request = ActionDispatch::Request.new(Rails.application.env_config.merge('QUERY_STRING' => query))
    span.set_attribute('url.query', request.filtered_path.delete_prefix('?'))
  end
  OpenTelemetry.tracer_provider.add_span_processor(query_filter)

  # Requests waiting for a thread or a connection do not show up in traces.
  # The values are read at each export, every 60 seconds by default.
  meter = OpenTelemetry.meter_provider.meter('starseeker')
  {
    # Puma.stats_hash resets backlog_max on every call. The gauges are read in
    # the order they are created, so this one comes first.
    'puma.backlog.max' => -> { Puma.stats_hash[:backlog_max] },
    # Includes requests waiting for a thread, so it can exceed puma.threads.max.
    'puma.threads.busy' => -> { Puma.stats_hash[:busy_threads] },
    'puma.threads.max' => -> { Puma.stats_hash[:max_threads] },
    'db.pool.size' => -> { ActiveRecord::Base.connection_pool.stat[:size] },
    'db.pool.busy' => -> { ActiveRecord::Base.connection_pool.stat[:busy] },
    'db.pool.waiting' => -> { ActiveRecord::Base.connection_pool.stat[:waiting] },
  }.each { |name, callback| meter.create_observable_gauge(name, callback:) }
end
