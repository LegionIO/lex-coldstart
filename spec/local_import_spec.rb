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
  let(:store_class) { Legion::Extensions::Agentic::Memory::Trace::Helpers::Store }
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

  def trace_rows(ids: nil, agent_id: agent, **)
    conditions = { partition_id: agent_id }
    conditions[:trace_id] = ids unless ids.nil?
    Legion::Data::Model::Local::Memory::Trace.on.where(conditions).all
  end

  def association_rows(**)
    Legion::Data::Model::Local::Memory::Association.on.where(partition_id: agent).all
  end

  def association_count(left:, right:, **)
    row = Legion::Data::Model::Local::Memory::Association.on.first(partition_id: agent, trace_id_a: left, trace_id_b: right)
    row&.fetch(:coactivation_count)
  end

  def open_local(**)
    Legion::Data::Local.setup(database: @database_path)
    require 'legion/extensions/agentic/memory/trace/models/trace'
    require 'legion/extensions/agentic/memory/trace/models/association'
    Legion::Data::Local.connected?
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
    client = client_class.new
    expect(ids.map { |id| client.trace(trace_id: id, agent_id: agent)[:trace] }).to all(include(partition_id: agent, origin: :imprint))
    expect(association_count(left: ids[0], right: ids[1])).to eq(1)
    expect(association_count(left: ids[1], right: ids[0])).to eq(1)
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
    open_local
    client = client_class.new
    old = client.store_trace(agent_id: agent, type: :semantic, content_payload: 'existing synthetic record', domain_tags: ['existing'])
    other = client.store_trace(agent_id: 'other-agent', type: :semantic, content_payload: 'separate synthetic record', domain_tags: ['existing'])
    rows = Legion::Data::Model::Local::Memory::Trace
    legacy = rows.on.first(trace_id: old[:trace_id]).except(:id).merge(trace_id: 'legacy-default-record', partition_id: 'default')
    rows.on.insert(legacy)
    prior = rows.on.first(trace_id: 'legacy-default-record')
    result = ingest.ingest_file(file_path: source, store_traces: true)
    expect(result).to include(success: true, committed: true, traces_stored: 3)
    expect(Legion::Data::Local.connected?).to be(true)
    expect(client.trace(trace_id: old[:trace_id], agent_id: agent)).to include(found: true)
    expect(client.trace(trace_id: other[:trace_id], agent_id: agent)).to include(found: false)
    expect(client.trace(trace_id: other[:trace_id], agent_id: 'other-agent')).to include(found: true)
    expect(rows.on.first(trace_id: 'legacy-default-record')).to eq(prior)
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
    expect(trace_rows(ids: ids).size).to eq(12)
    expect(association_rows.size).to eq(90)
    expect(association_rows.any? { |row| ids.last(2).include?(row[:trace_id_a]) || ids.last(2).include?(row[:trace_id_b]) }).to be(false)
  end

  it 'rejects malformed or overflowing input before opening storage' do
    expect(Legion::Data::Local).not_to receive(:setup)
    Legion::Settings.with_overlay(extensions: { coldstart: { ingest: { max_traces: 1 } } }) do
      expect(ingest.ingest_file(file_path: source, store_traces: true)).to include(success: false, error: :invalid_document, traces_stored: 0)
    end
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
    expect(trace_rows.size).to eq(0)
  end

  it 'retains confirmed earlier rows and the original pending id after an actual later write failure' do
    open_local
    calls = 0
    allow_any_instance_of(store_class).to receive(:flush).and_wrap_original do |original, **arguments|
      calls += 1
      Legion::Data::Model::Local::Memory::Trace.on.update(unavailable_trace_column: 1) if calls == 2
      original.call(**arguments)
    end
    result = ingest.ingest_file(file_path: source, store_traces: true)
    expect(result).to include(
      success: false, committed: nil, error: :persistence_failed, traces_stored: nil, confirmed_traces_stored: 1
    )
    expect(Legion::Data::Local.connected?).to be(true)
    expect(trace_rows.map { |row| row[:trace_id] }).to eq(result[:traces].map { |row| row[:trace_id] })
    expect(result[:prepared_trace_ids].size).to eq(3)
    expect(result[:pending_trace_id]).to eq(result[:prepared_trace_ids][1])
    expect(calls).to eq(2)
  end

  it 'retains all accepted traces when a native section association update fails' do
    open_local
    calls = 0
    allow_any_instance_of(store_class).to receive(:flush).and_wrap_original do |original, **arguments|
      calls += 1
      Legion::Data::Model::Local::Memory::Association.on.update(unavailable_link_column: 1) if calls == 4
      original.call(**arguments)
    end
    result = ingest.ingest_file(file_path: source, store_traces: true)
    expect(result).to include(success: false, committed: nil, error: :persistence_failed, confirmed_traces_stored: 3,
                              confirmed_links_recorded: 0, links_recorded: nil)
    expect(trace_rows.size).to eq(3)
    expect(association_rows).to be_empty
  end

  it 'retains actual writes and stops when the configured agent selection changes' do
    open_local
    configuration = Legion::Extensions::Agentic::Memory.settings.dup
    allow(Legion::Extensions::Agentic::Memory).to receive(:settings).and_return(configuration)
    allow_any_instance_of(store_class).to receive(:flush).and_wrap_original do |original, **arguments|
      result = original.call(**arguments)
      configuration[:agent_id] = 'another-agent'
      result
    end
    expect(ingest.ingest_file(file_path: source, store_traces: true)).to include(
      success: false, committed: false, error: :scope_changed, traces_stored: 1, confirmed_traces_stored: 1
    )
    expect(trace_rows.size).to eq(1)
  end

  it 'preserves original ids and unknown outcome when a real persisted write loses its acknowledgement' do
    open_local
    calls = 0
    allow_any_instance_of(store_class).to receive(:flush).and_wrap_original do |original, **arguments|
      calls += 1
      original.call(**arguments)
      raise Sequel::DatabaseDisconnectError, 'synthetic lost write acknowledgement'
    end
    result = ingest.ingest_file(file_path: source, store_traces: true)
    expect(result).to include(
      success: false, committed: nil, error: :persistence_failed, traces_stored: nil, links_recorded: nil,
      confirmed_traces_stored: 0, confirmed_links_recorded: 0
    )
    expect(trace_rows.map { |row| row[:trace_id] }).to eq([result[:pending_trace_id]])
    expect(result[:pending_trace_id]).to eq(result[:prepared_trace_ids].first)
    expect(calls).to eq(1)
  end

  it 'preserves an existing connection when the optional Memory client cannot load' do
    open_local
    allow_any_instance_of(Legion::Extensions::Coldstart::Helpers::LocalImport).to receive(:require).and_call_original
    allow_any_instance_of(Legion::Extensions::Coldstart::Helpers::LocalImport).to receive(:require)
      .with('legion/extensions/agentic/memory/trace/client').and_raise(LoadError, 'synthetic missing optional client')
    expect(ingest.ingest_file(file_path: source, store_traces: true)).to include(
      success: false, committed: false, error: :memory_unavailable, traces_stored: 0
    )
    expect(Legion::Data::Local.connected?).to be(true)
    expect(trace_rows.size).to eq(0)
  end

  it 'refuses unavailable native local storage without closing the caller connection' do
    open_local
    allow(Legion::Data::Model::Local::Memory::Trace).to receive(:on).and_raise(Sequel::DatabaseError, 'synthetic unavailable model')
    expect(ingest.ingest_file(file_path: source, store_traces: true)).to include(
      success: false, committed: false, error: :local_store_unavailable, traces_stored: 0
    )
    expect(Legion::Data::Local.connected?).to be(true)
  end

  it 'keeps the legacy mixin and module API incapable of invoking the instance writer' do
    expect(Legion::Extensions::Coldstart::Helpers::LocalImport).not_to receive(:new)
    legacy = Object.new.extend(Legion::Extensions::Coldstart::Runners::Ingest)
    expect(legacy.ingest_file(file_path: source, store_traces: true, agent_id: agent)).to include(success: false, traces_stored: 0)
    expect(legacy.ingest_directory(dir_path: @directory, store_traces: true, agent_id: agent)).to include(success: false, total_stored: 0)
    expect(Legion::Extensions::Coldstart::Runners::Ingest).not_to respond_to(:ingest_file)
  end
end
