# frozen_string_literal: true

require 'spec_helper'
require 'open3'
require 'rbconfig'
require 'tmpdir'

RSpec.describe 'Historical Coldstart require and native discovery' do
  it 'loads the real instance-only mixin before extension discovery in a standalone process' do
    script = <<~RUBY
      require 'legion/settings'
      Legion::Settings.load(config_file: ARGV.fetch(1), force: true)
      require 'legion/extensions/coldstart/runners/ingest'
      legacy = Legion::Extensions::Coldstart::Runners::Ingest
      abort unless legacy.equal?(Legion::Extensions::Coldstart::Compat::Ingest)
      abort if legacy.respond_to?(:preview_ingest, true) || legacy.respond_to?(:ingest_file, true)
      receiver = Object.new.extend(legacy)
      result = receiver.preview_ingest(file_path: ARGV.fetch(0))
      abort unless result[:success] && result[:traces].any? { |trace| trace[:content_payload] == 'synthetic local note' }
      abort if receiver.ingest_file(file_path: ARGV.fetch(0))[:success]
      abort if Legion::Data::Local.connected?
    RUBY
    with_synthetic_source do |directory, source, configuration|
      _output, error, status = Open3.capture3(
        { 'HOME' => directory, 'LEGION_DNS_BOOTSTRAP' => 'false' }, RbConfig.ruby, '-I', File.expand_path('../lib', __dir__),
        '-e', script, source, configuration, chdir: directory
      )
      expect(status).to be_success, error
    end
  end

  it 'excludes the compatibility file from real host builders, HTTP routes and MCP discovery' do
    script = <<~RUBY
      host_lib = File.join(ARGV.fetch(0), 'lib')
      $LOAD_PATH.unshift(host_lib)
      require 'legion/logging'
      require 'legion/settings'
      Legion::Logging.setup(level: 'fatal', format: :text, async: false, log_file: File::NULL, log_stdout: false, color: false)
      Legion::Settings.load(config_file: ARGV.fetch(2), force: true)
      require 'legion/extensions/helpers/segments'
      require 'legion/extensions/helpers/lex'
      require 'legion/extensions/actors/once'
      require 'legion/extensions/builders/helpers'
      require 'legion/extensions/builders/runners'
      require 'legion/extensions/builders/actors'
      require 'legion/extensions/builders/routes'
      require 'sinatra/base'
      require 'rack/mock'
      require 'legion/api/router'
      require 'legion/api/lex_dispatch'
      require 'legion/tools/registry'
      require 'legion/tools/discovery'
      require 'legion/extensions/coldstart/runners/ingest'

      extension = Legion::Extensions::Coldstart
      extension.extend(Legion::Extensions::Helpers::Lex)
      extension.extend(Legion::Extensions::Builder::Helpers)
      extension.extend(Legion::Extensions::Builder::Runners)
      extension.extend(Legion::Extensions::Builder::Actors)
      extension.extend(Legion::Extensions::Builder::Routes)
      expected = File.join(host_lib, 'legion/extensions/builders/runners.rb')
      abort unless extension.method(:runner_files).super_method.source_location.first == expected
      abort unless extension.method(:build_runners).source_location.first == expected
      abort if extension.runner_files.any? { |path| File.basename(path) == 'ingest.rb' }
      extension.build_helpers
      extension.build_runners
      extension.build_actors
      abort unless extension.runners.keys == [:coldstart]
      abort unless extension.actors.keys == [:imprint] && extension.actors[:imprint][:type] == 'literal'
      abort unless extension.runner_modules == [Legion::Extensions::Coldstart::Runners::Coldstart]

      router = Legion::API::Router.new
      Legion::API.define_singleton_method(:router) { router }
      extension.build_routes
      abort unless extension.routes.empty? && router.extension_routes.empty?
      Legion::Tools::Discovery.send(:discover_runners, extension)
      abort unless Legion::Tools::Registry.all_tools.empty?

      legacy = Object.new.extend(Legion::Extensions::Coldstart::Runners::Ingest)
      abort unless legacy.preview_ingest(file_path: ARGV.fetch(1))[:success]
      Legion::Extensions::Coldstart::Ingest.define_singleton_method(:new) { raise 'unexpected reader construction' }
      abort if legacy.ingest_file(file_path: ARGV.fetch(1), store_traces: true)[:success]
      abort if legacy.ingest_directory(dir_path: File.dirname(ARGV.fetch(1)), store_traces: true)[:success]
      abort if Legion::Extensions::Coldstart::Runners::Ingest.respond_to?(:preview_ingest, true)

      app = Class.new(Sinatra::Base)
      app.set :host_authorization, permitted: :any
      app.register(Legion::API::Routes::LexDispatch)
      request = Rack::MockRequest.new(app)
      response = request.post('/api/extensions/coldstart/runners/ingest/preview_ingest',
                              input: Legion::JSON.dump({ file_path: ARGV.fetch(1) }), 'CONTENT_TYPE' => 'application/json')
      abort unless response.status == 404
      abort if Legion::Data::Local.connected?
      abort if $LOADED_FEATURES.any? { |path| path.include?('/legion/llm/') }
    RUBY
    host = ENV.fetch('COLDSTART_TEST_HOST_PATH', Gem.loaded_specs.fetch('legionio').full_gem_path)
    with_synthetic_source do |directory, source, configuration|
      _output, error, status = Open3.capture3(
        { 'HOME' => directory, 'LEGION_DNS_BOOTSTRAP' => 'false' }, RbConfig.ruby, '-I', File.expand_path('../lib', __dir__),
        '-e', script, host, source, configuration, chdir: directory
      )
      expect(status).to be_success, error
    end
  end

  def with_synthetic_source
    Dir.mktmpdir do |temporary|
      directory = File.realpath(temporary)
      source = File.join(directory, 'MEMORY.md')
      configuration = File.join(directory, 'settings.json')
      File.write(source, "## Architecture\n- synthetic local note\n")
      File.write(configuration, Legion::JSON.dump({ api: { lex_routes: { enabled: true } } }))
      yield directory, source, configuration
    end
  end
end
