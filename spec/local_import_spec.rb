# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'open3'
require 'rbconfig'
require 'legion/extensions/agentic/memory/trace/client'

RSpec.describe 'Coldstart explicit local Memory imports' do
  let(:ingest) { Legion::Extensions::Coldstart::Ingest.new }
  let(:memory) { Legion::Extensions::Agentic::Memory::Trace }
  let(:client_class) { Legion::Extensions::Agentic::Memory::Trace::Client }
  let(:source) { File.join(@directory, 'CLAUDE.md') }
  let(:agent) { 'selected-agent' }

  around do |example|
    raise 'an unrelated local connection is already open' if Legion::Data::Local.connected?

    Dir.mktmpdir do |directory|
      @directory = File.realpath(directory)
      @database_path = File.join(@directory, 'memory.sqlite3')
      File.write(source, "## Architecture\n- first synthetic fact\n- second synthetic fact\n## Workflow\n- third synthetic fact\n")
      configuration = { extensions: { agentic: { memory: { agent_id: agent } } }, data: { local: { database: @database_path } } }
      Legion::Settings.with_overlay(**configuration) { example.run }
    ensure
      Legion::Data::Local.shutdown if Legion::Data::Local.connected? && Legion::Data::Local.db_path == @database_path
      Legion::Extensions::Coldstart::Helpers::Bootstrap.reset!
    end
  end

  before do
    expect(memory).not_to receive(:shared_store)
    expect(Legion::Extensions::Agentic::Memory::Trace::Helpers::CacheStore).not_to receive(:new)
    expect(Legion::Extensions::Agentic::Memory::Trace::Helpers::PostgresStore).not_to receive(:new)
  end

  def scoped_view(ids: nil, agent_id: agent)
    selection = ids.nil? ? {} : { trace_ids: ids, links: true }
    Legion::Extensions::Agentic::Memory::Trace::Helpers::Store.new(
      partition_id: agent_id, selection: selection
    )
  end

  def open_local
    Legion::Data::Local.setup(database: @database_path)
    Legion::Data::Local.connection
  end

  it 'keeps default previews and dry runs independent of Memory storage and accepts an explicit dot directory' do
    expect(Legion::Extensions::Coldstart::Helpers::LocalImport).not_to receive(:new)
    expect(Legion::Data::Local).not_to receive(:setup)
    expect(ingest.ingest_file(file_path: source)).to include(success: true, traces_stored: 0)
    expect(ingest.ingest_file(file_path: source, store_traces: false)).to include(success: true, traces_stored: 0)
    Dir.chdir(@directory) do
      expect(ingest.ingest_directory(dir_path: '.', store_traces: false)).to include(success: true, files_found: 1, total_stored: 0)
    end
    expect(File).not_to exist(@database_path)
  end

  it 'opens native local storage for an opted-in cold caller, commits real rows and links, and closes its handle' do
    result = ingest.ingest_file(file_path: source, store_traces: true)
    expect(result).to include(success: true, committed: true, agent_id: agent, traces_parsed: 3, traces_stored: 3, links_recorded: 1)
    expect(Legion::Data::Local.connected?).to be(false)
    open_local
    ids = result[:traces].map { |row| row[:trace_id] }
    view = scoped_view(ids: ids)
    expect(ids.map { |id| view.trace(trace_id: id) }).to all(include(partition_id: agent, origin: :imprint))
    expect(view.associations.dig(ids[0], ids[1])).to eq(1)
    expect(view.associations.dig(ids[1], ids[0])).to eq(1)
    expect(Legion::Extensions::Coldstart::Helpers::Bootstrap.instance.observation_count).to eq(0)
  end

  it 'loads the optional client and native local migrations for a fresh standalone process' do
    script = <<~RUBY
      require 'legion/extensions/coldstart/ingest'
      Legion::Logging.setup(level: 'fatal', log_file: File::NULL, log_stdout: false)
      Legion::Settings.with_overlay(extensions: { agentic: { memory: { agent_id: 'standalone-agent' } } },
                                    data: { local: { database: ARGV.fetch(1) } }) do
        abort if Legion::Data::Local.connected?
        result = Legion::Extensions::Coldstart::Ingest.new.ingest_file(file_path: ARGV.fetch(0), store_traces: true)
        abort unless result[:success] && result[:committed] && result[:traces_stored] == 3 && result[:links_recorded] == 1
        abort if Legion::Data::Local.connected?
        Legion::Data::Local.setup(database: ARGV.fetch(1))
        client = Legion::Extensions::Agentic::Memory::Trace::Client.new
        abort unless result[:traces].all? { |row| client.trace(trace_id: row[:trace_id], agent_id: 'standalone-agent')[:found] }
        Legion::Data::Local.shutdown
      end
    RUBY
    _output, error, status = Open3.capture3(
      { 'HOME' => @directory, 'LEGION_DNS_BOOTSTRAP' => 'false' }, RbConfig.ruby, '-Ilib', '-e', script, source, @database_path
    )
    expect(status).to be_success, error
  end

  it 'preserves an existing caller handle and rows, and exposes the committed result through the same native scoped reader' do
    database = open_local
    client = client_class.new
    old = client.store_trace(agent_id: agent, type: :semantic, content_payload: 'existing synthetic record', domain_tags: ['existing'])
    other = client.store_trace(agent_id: 'other-agent', type: :semantic, content_payload: 'separate synthetic record', domain_tags: ['existing'])
    rows = Legion::Data::Model::Local::Memory::Trace.on(database: database)
    legacy = rows.first(trace_id: old[:trace_id]).except(:id).merge(trace_id: 'legacy-default-record', partition_id: 'default')
    rows.insert(legacy)
    prior = rows.first(trace_id: 'legacy-default-record')
    result = ingest.ingest_file(file_path: source, store_traces: true)
    expect(result).to include(success: true, committed: true, traces_stored: 3)
    expect(Legion::Data::Local.connection).to equal(database)
    expect(client.trace(trace_id: old[:trace_id], agent_id: agent)).to include(found: true)
    expect(client.trace(trace_id: other[:trace_id], agent_id: agent)).to include(found: false)
    expect(client.trace(trace_id: other[:trace_id], agent_id: 'other-agent')).to include(found: true)
    expect(rows.first(trace_id: 'legacy-default-record')).to eq(prior)
    found = client.retrieve_by_domain(domain_tag: 'architecture', agent_id: agent)
    expect(found[:traces].map { |row| row[:trace_id] }).to match_array(result[:traces].first(2).map { |row| row[:trace_id] })
  end

  it 'commits a directory batch with section links bounded by the configured limit' do
    File.write(File.join(@directory, 'MEMORY.md'), "## Architecture\n- fourth synthetic fact\n- fifth synthetic fact\n")
    Legion::Settings.with_overlay(extensions: { coldstart: { ingest: { coactivation_limit: 0 } } }) do
      result = ingest.ingest_directory(dir_path: @directory, store_traces: true)
      expect(result).to include(success: true, committed: true, files_found: 2, total_parsed: 5, total_stored: 5, links_recorded: 0)
    end
  end

  it 'rejects invalid/default scope before opening local storage or changing a caller handle' do
    expect(Legion::Data::Local).not_to receive(:setup)
    expect(Legion::Data::Local).not_to receive(:shutdown)
    %w[default anonymous unknown].each do |id|
      expect(ingest.ingest_file(file_path: source, store_traces: true, agent_id: id)).to include(
        success: false, committed: false, error: :invalid_scope, traces_stored: 0
      )
    end
    Legion::Settings.with_overlay(extensions: { agentic: { memory: { agent_id: 'default' } } }) do
      expect(ingest.ingest_file(file_path: source, store_traces: true)).to include(success: false, error: :invalid_scope, traces_stored: 0)
    end
    expect(File).not_to exist(@database_path)
  end

  it 'keeps all candidates while bounding section coactivation work to ten accepted traces' do
    items = (1..12).map { |number| "- synthetic fact #{number}\n" }.join
    File.write(source, "## Architecture\n#{items}")
    result = ingest.ingest_file(file_path: source, store_traces: true)
    expect(result).to include(success: true, committed: true, traces_stored: 12, links_recorded: 45)
    open_local
    ids = result[:traces].map { |row| row[:trace_id] }
    view = scoped_view(ids: ids)
    expect(view.count).to eq(12)
    expect(view.associations.values.sum(&:size)).to eq(90)
    expect(ids.last(2).any? { |id| view.associations.key?(id) }).to be(false)
  end

  it 'keeps malformed/overflow input out of a storage transaction' do
    expect(Legion::Data::Local).not_to receive(:setup)
    Legion::Settings.with_overlay(extensions: { coldstart: { ingest: { max_traces: 1 } } }) do
      expect(ingest.ingest_file(file_path: source, store_traces: true)).to include(success: false, error: :invalid_document, traces_stored: 0)
    end
  end

  it 'refuses a caller transaction without writing or closing that connection' do
    database = open_local
    database.transaction do
      expect(ingest.ingest_file(file_path: source, store_traces: true)).to include(
        success: false, committed: false, error: :transaction_in_progress, traces_stored: 0
      )
    end
    expect(Legion::Data::Local.connection).to equal(database)
    expect(scoped_view.count).to eq(0)
  end

  it 'refuses a document tag that claims another owner without writing any candidate' do
    open_local
    directory = File.join(@directory, 'owner:other-person')
    Dir.mkdir(directory)
    path = File.join(directory, 'CLAUDE.md')
    File.write(path, "## Architecture\n- synthetic attributed text\n")
    expect(ingest.ingest_file(file_path: path, store_traces: true)).to include(
      success: false, committed: false, error: :identity_required, traces_stored: 0
    )
    expect(scoped_view.count).to eq(0)
  end

  it 'rolls back an earlier successful write when a later native write returns failure' do
    database = open_local
    calls = 0
    allow_any_instance_of(client_class).to receive(:store_trace).and_wrap_original do |original, **arguments|
      calls += 1
      calls == 2 ? { success: false, stored: false, reason: :persistence_failed } : original.call(**arguments)
    end
    expect(ingest.ingest_file(file_path: source, store_traces: true)).to include(
      success: false, committed: false, error: :persistence_failed, traces_stored: 0, traces: []
    )
    expect(Legion::Data::Local.connection).to equal(database)
    expect(scoped_view.count).to eq(0)
  end

  it 'rolls back all traces when a native section association cannot be committed' do
    open_local
    allow_any_instance_of(client_class).to receive(:hebbian_link).and_return(success: false, linked: false, reason: :persistence_failed)
    result = ingest.ingest_file(file_path: source, store_traces: true)
    expect(result).to include(success: false, committed: false, error: :persistence_failed, traces_stored: 0)
    expect(scoped_view.count).to eq(0)
  end

  it 'rolls back accepted provisional writes if the configured agent selection changes' do
    open_local
    configuration = Legion::Extensions::Agentic::Memory.settings.dup
    allow(Legion::Extensions::Agentic::Memory).to receive(:settings).and_return(configuration)
    allow_any_instance_of(client_class).to receive(:store_trace).and_wrap_original do |original, **arguments|
      result = original.call(**arguments)
      configuration[:agent_id] = 'another-agent'
      result
    end
    expect(ingest.ingest_file(file_path: source, store_traces: true)).to include(
      success: false, committed: false, error: :scope_changed, traces_stored: 0
    )
    expect(scoped_view.count).to eq(0)
  end

  it 'reports zero writes if the database refuses entry to the owning transaction' do
    database = open_local
    allow(database).to receive(:transaction).with(mode: :immediate).and_raise(Sequel::DatabaseError, 'synthetic connection lost')
    expect(ingest.ingest_file(file_path: source, store_traces: true)).to include(
      success: false, committed: false, error: :persistence_failed, traces_stored: 0
    )
  end

  it 'reports unknown counts when terminal acknowledgement is lost, even when rows reached SQLite' do
    database = open_local
    # Lose all terminal callbacks, including the import's commit acknowledgement.
    allow(database).to receive(:after_commit)
    expect(ingest.ingest_file(file_path: source, store_traces: true)).to include(
      success: false, committed: nil, error: :commit_unknown, traces_stored: nil, links_recorded: nil
    )
    expect(scoped_view.count).to eq(3)
  end

  it 'does not equate Sequel rollback notification with rollback after a lost outer COMMIT acknowledgement' do
    database = open_local
    attempted = notified = false
    allow(database).to receive(:after_rollback).and_wrap_original do |original, options = {}, &callback|
      original.call(options) do
        notified = true if options.empty?
        callback.call
      end
    end
    allow(database).to receive(:commit_transaction).and_wrap_original do |original, connection, options|
      result = original.call(connection, options)
      if options[:mode] == :immediate && !options[:savepoint]
        attempted = true
        raise Sequel::DatabaseDisconnectError, 'synthetic lost outer COMMIT acknowledgement'
      end
      result
    end

    expect(ingest.ingest_file(file_path: source, store_traces: true)).to include(
      success: false, committed: nil, error: :commit_unknown, traces_stored: nil, links_recorded: nil
    )
    expect(attempted).to be(true)
    expect(notified).to be(true)
    expect(scoped_view.count).to eq(3)
  end

  it 'preserves an existing connection when the optional Memory client cannot load' do
    database = open_local
    allow_any_instance_of(Legion::Extensions::Coldstart::Helpers::LocalImport).to receive(:require).and_call_original
    allow_any_instance_of(Legion::Extensions::Coldstart::Helpers::LocalImport).to receive(:require)
      .with('legion/extensions/agentic/memory/trace/client').and_raise(LoadError, 'synthetic missing optional client')
    expect(ingest.ingest_file(file_path: source, store_traces: true)).to include(
      success: false, committed: false, error: :memory_unavailable, traces_stored: 0
    )
    expect(Legion::Data::Local.connection).to equal(database)
    expect(scoped_view.count).to eq(0)
  end

  it 'refuses unavailable native local storage without closing the caller connection' do
    database = open_local
    allow(memory).to receive(:local_database).and_return(nil)
    expect(ingest.ingest_file(file_path: source, store_traces: true)).to include(
      success: false, committed: false, error: :local_store_unavailable, traces_stored: 0
    )
    expect(Legion::Data::Local.connection).to equal(database)
  end

  it 'keeps the legacy mixin and module API incapable of invoking the instance writer' do
    expect(Legion::Extensions::Coldstart::Helpers::LocalImport).not_to receive(:new)
    legacy = Object.new.extend(Legion::Extensions::Coldstart::Runners::Ingest)
    expect(legacy.ingest_file(file_path: source, store_traces: true, agent_id: agent)).to include(success: false, traces_stored: 0)
    expect(legacy.ingest_directory(dir_path: @directory, store_traces: true, agent_id: agent)).to include(success: false, total_stored: 0)
    expect(Legion::Extensions::Coldstart::Runners::Ingest).not_to respond_to(:ingest_file)
  end
end
