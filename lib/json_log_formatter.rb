require 'json'
require 'logger'
require 'time'

# Writes one JSON object per line, so that log collectors get fields instead of
# text to parse. Loaded by config/environments/production.rb, before autoloading
# is set up.
class JsonLogFormatter < Logger::Formatter
  ANSI_COLOR = /\e\[[\d;]*m/

  def call(severity, time, progname, message)
    entry = {timestamp: time.utc.iso8601(3), level: severity}
    entry[:progname] = progname if progname
    # ActiveSupport::TaggedLogging extends the formatter with current_tags and
    # tags_text, and has already put the tags in front of the message.
    if respond_to?(:tags_text) && current_tags.any?
      entry[:tags] = current_tags
      message = message.gsub(/^#{Regexp.escape(tags_text)}/, '') if message.is_a?(String)
    end

    # JSON.generate raises on invalid UTF-8, which would fail the request.
    text = msg2str(message).dup.force_encoding(Encoding::UTF_8).scrub.gsub(ANSI_COLOR, '')
    "#{JSON.generate(entry.merge(parse_fields(text) || {message: text.strip}))}\n"
  end

  private

  # Lograge hands over each request as a JSON string.
  def parse_fields(text)
    return unless text.start_with?('{')

    fields = JSON.parse(text)
    fields if fields.is_a?(Hash)
  rescue JSON::ParserError
    nil
  end
end
