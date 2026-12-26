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
      initial = { imprint_ramp_length: 30, ingest: { default_trace_type: 'procedural', sections: { gotchas: { valence: 0 } } } }
      File.write(path, Legion::JSON.dump({ extensions: { coldstart: initial, sibling: { enabled: false } } }))
      Legion::Settings.load(config_file: path, force: true)
      require 'legion/extensions/coldstart/helpers/claude_parser'
      parser = Legion::Extensions::Coldstart::Helpers::ClaudeParser
      abort unless parser.classify_section('Other notes') == :procedural
      abort unless parser.classify_valence('Gotchas') == { valence: 0, intensity: 0.5 }
      require 'legion/extensions/coldstart/client'

      abort if Legion::Data::Local.connected?
      abort unless Legion::Data::Local.registered_migrations.key?(:coldstart)
      abort unless Legion::Settings[:extensions][:sibling] == { enabled: false }
      client = Legion::Extensions::Coldstart::Client.new
      abort if client.begin_imprint[:success]
      Legion::Extensions::Coldstart::Helpers::Bootstrap.verify_with { { containment: true, authority: true, privacy: true } }
      abort unless client.begin_imprint[:success]
      abort unless client.record_observation[:observation_count] == 1
      abort unless client.coldstart_progress[:imprint_progress] == 1.0 / 80
      File.write(path, Legion::JSON.dump({ extensions: { coldstart: { imprint_entropy_baseline: 10 }, sibling: { enabled: false } } }))
      Legion::Settings.reload!
      abort unless parser.classify_section('Other notes') == :semantic
      abort unless parser.classify_valence('Gotchas') == { valence: -0.4, intensity: 0.5 }
      abort unless client.coldstart_progress[:imprint_progress] == 1.0 / 60
      abort unless Legion::Settings[:extensions][:sibling] == { enabled: false }
    RUBY
    Dir.mktmpdir do |dir|
      env = { 'HOME' => dir, 'LEGION_DNS_BOOTSTRAP' => 'false' }
      _output, error, status = Open3.capture3(env, RbConfig.ruby, '-Ilib', '-e', script, File.join(dir, 'settings.json'))
      expect(status).to be_success, error
    end
  end

  it 'registers the same runner definitions when the client or host loads first' do
    definition_module = <<~RUBY
      module Legion
        module Extensions
          module Definitions
            def definition(name, **options)
              @definitions ||= {}
              @definitions[name.to_sym] = options
            end

            def definitions
              @definitions || {}
            end
          end
        end
      end
    RUBY
    suffix = <<~RUBY
      require 'legion/extensions/coldstart/helpers/coldstart_definitions'
      expected = %i[begin_imprint coldstart_progress imprint_active? current_multiplier]
      abort unless Legion::Extensions::Coldstart::Runners::Coldstart.definitions.keys == expected
    RUBY
    sources = [
      "require 'legion/extensions/coldstart/client'\n#{definition_module}#{suffix}",
      "#{definition_module}require 'legion/extensions/coldstart/client'\n#{suffix}"
    ]

    Dir.mktmpdir do |dir|
      sources.each do |source|
        _output, error, status = Open3.capture3({ 'HOME' => dir, 'LEGION_DNS_BOOTSTRAP' => 'false' }, RbConfig.ruby, '-Ilib', '-e', source)
        expect(status).to be_success, error
      end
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
