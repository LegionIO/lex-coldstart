# frozen_string_literal: true

require 'legion/extensions/coldstart/client'
require 'open3'
require 'rbconfig'
require 'tmpdir'

RSpec.describe Legion::Extensions::Coldstart::Client do
  it 'loads the local dependency and default settings before discovery without connecting to a database' do
    script = <<~RUBY
      require 'legion/settings'
      path = ARGV.fetch(0)
      File.write(path, Legion::JSON.dump({ extensions: { coldstart: { imprint_ramp_length: 30 }, sibling: { enabled: false } } }))
      Legion::Settings.load(config_file: path, force: true)
      require 'legion/extensions/coldstart/client'

      abort if Legion::Data::Local.connected?
      abort unless Legion::Data::Local.registered_migrations.key?(:coldstart)
      abort unless Legion::Settings[:extensions][:sibling] == { enabled: false }
      client = Legion::Extensions::Coldstart::Client.new
      abort unless client.begin_imprint[:success]
      abort unless client.record_observation[:observation_count] == 1
      abort unless client.coldstart_progress[:imprint_progress] == 1.0 / 80
      File.write(path, Legion::JSON.dump({ extensions: { coldstart: { imprint_entropy_baseline: 10 }, sibling: { enabled: false } } }))
      Legion::Settings.reload!
      abort unless client.coldstart_progress[:imprint_progress] == 1.0 / 60
      abort unless Legion::Settings[:extensions][:sibling] == { enabled: false }
    RUBY
    Dir.mktmpdir do |dir|
      env = { 'HOME' => dir, 'LEGION_DNS_BOOTSTRAP' => 'false' }
      _output, error, status = Open3.capture3(env, RbConfig.ruby, '-Ilib', '-e', script, File.join(dir, 'settings.json'))
      expect(status).to be_success, error
    end
  end

  it 'responds to coldstart runner methods' do
    client = described_class.new
    expect(client).to respond_to(:begin_imprint)
    expect(client).to respond_to(:record_observation)
    expect(client).to respond_to(:coldstart_progress)
    expect(client).to respond_to(:imprint_active?)
    expect(client).to respond_to(:current_multiplier)
  end
end
