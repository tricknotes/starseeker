require 'json_log_formatter'

describe JsonLogFormatter do
  let(:io) { StringIO.new }
  let(:logger) { ActiveSupport::TaggedLogging.logger(io, formatter: JsonLogFormatter.new) }
  let(:entries) { io.string.lines.map {|line| JSON.parse(line) } }

  it 'writes a message with its time and level' do
    logger.warn 'Something happened'

    expect(entries).to match [{'timestamp' => /\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z\z/, 'level' => 'WARN', 'message' => 'Something happened'}]
  end

  it 'keeps a message with line breaks on one line' do
    logger.error "RuntimeError failed:\n  app/models/user.rb:1"

    expect(entries.map { _1['message'] }).to eq ["RuntimeError failed:\n  app/models/user.rb:1"]
  end

  it 'moves tags out of every line of the message' do
    logger.tagged('request-id') { logger.info "first\n[request-id] second" }

    expect(entries.first).to include('tags' => ['request-id'], 'message' => "first\nsecond")
  end

  it 'merges the fields of a message that is a JSON object' do
    logger.tagged('request-id') { logger.info({status: 200, path: '/'}.to_json) }

    expect(entries.first).to include('status' => 200, 'path' => '/', 'tags' => ['request-id'])
    expect(entries.first).not_to have_key('message')
  end

  it 'keeps a message that only looks like JSON' do
    logger.info '{not json}'

    expect(entries.first).to include('message' => '{not json}')
  end

  it 'writes exceptions, and values that are not strings' do
    logger.error RuntimeError.new('failed')
    logger.info nil

    expect(entries.map { _1['message'] }).to match [/\Afailed \(RuntimeError\)/, 'nil']
  end

  it 'removes terminal colors and replaces invalid bytes' do
    logger.add Logger::INFO, "Send mail to \e[36malice\e[39m \xFF"

    expect(entries.first).to include('message' => "Send mail to alice \uFFFD")
  end
end
