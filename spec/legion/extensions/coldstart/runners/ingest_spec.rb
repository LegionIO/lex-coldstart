# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/coldstart/client'

RSpec.describe Legion::Extensions::Coldstart::Runners::Ingest do
  let(:runner) { Object.new.extend(described_class) }
  let(:fixture_dir) { File.expand_path('../../../../fixtures', __dir__) }
  let(:memory_path) { File.join(fixture_dir, 'sample_memory.md') }
  let(:claude_path) { File.join(fixture_dir, 'sample_claude.md') }

  describe '#ingest_file' do
    it 'parses a MEMORY.md file' do
      result = runner.ingest_file(file_path: memory_path, store_traces: false)
      expect(result[:file]).to eq(memory_path)
      expect(result[:file_type]).to eq(:memory)
      expect(result[:traces_parsed]).to be > 0
    end

    it 'parses a CLAUDE.md file' do
      result = runner.ingest_file(file_path: claude_path, store_traces: false)
      expect(result[:file]).to eq(claude_path)
      expect(result[:file_type]).to eq(:claude_md)
      expect(result[:traces_parsed]).to be > 0
    end

    it 'returns error for missing file' do
      result = runner.ingest_file(file_path: '/nonexistent/file.md')
      expect(result[:error]).to eq('file not found')
    end

    it 'returns traces when store_traces is false' do
      result = runner.ingest_file(file_path: memory_path, store_traces: false)
      expect(result[:traces]).to be_an(Array)
      expect(result[:traces]).not_to be_empty
      expect(result[:traces].first).to have_key(:trace_type)
    end

    it 'includes firmware traces from Hard Rules' do
      result = runner.ingest_file(file_path: memory_path, store_traces: false)
      firmware = result[:traces].select { |t| t[:trace_type] == :firmware }
      expect(firmware.size).to eq(2)
    end
  end

  context 'with the optional trace client loaded' do
    let(:store) { double('trace store', flush: true, record_coactivation: true) }
    let(:trace_client) { double('trace client') }
    let(:client) { Legion::Extensions::Coldstart::Client.new }

    before do
      Legion::Extensions::Coldstart::Helpers::Bootstrap.reset!
      stub_const('Legion::Extensions::Agentic::Memory::Trace', Module.new)
      stub_const('Legion::Extensions::Agentic::Memory::Trace::Client', Class.new)
      allow(Legion::Extensions::Agentic::Memory::Trace).to receive(:shared_store).and_return(store)
      allow(Legion::Extensions::Agentic::Memory::Trace::Client).to receive(:new).with(store: store).and_return(trace_client)
    end

    after { Legion::Extensions::Coldstart::Helpers::Bootstrap.reset! }

    it 'uses the same observation window as a client without adding observations during ingestion' do
      flags = []
      allow(trace_client).to receive(:store_trace) do |**fields|
        flags << fields[:imprint_active]
        { trace_id: flags.size }
      end

      Legion::Settings.with_overlay(extensions: { coldstart: { imprint_entropy_baseline: 1, imprint_ramp_length: 1 } }) do
        client.begin_imprint
        first = runner.ingest_file(file_path: memory_path)
        expect(first[:traces_stored]).to be_positive
        expect(flags).to eq(Array.new(first[:traces_stored], true))
        expect(client.coldstart_progress[:observation_count]).to eq(0)

        2.times { client.record_observation }
        second = runner.ingest_file(file_path: memory_path)
        expect(flags.last(second[:traces_stored])).to eq(Array.new(first[:traces_stored], false))
        expect(client.coldstart_progress[:observation_count]).to eq(2)
      end
    end

    it 'links accepted traces from the same section while keeping failed writes out of the links' do
      id = 0
      allow(trace_client).to receive(:store_trace) do
        id += 1
        id == 4 ? { success: false, stored: false } : { trace_id: id }
      end

      result = runner.ingest_file(file_path: memory_path)
      expect(result).to include(success: false, traces_stored: result[:traces_parsed] - 1)
      expect(store).to have_received(:record_coactivation).with(2, 3)
      expect(store).not_to have_received(:record_coactivation).with(3, 5)
      expect(store).to have_received(:record_coactivation).with(5, 6)
    end

    it 'rejects invalid settings before storing any traces' do
      expect(trace_client).not_to receive(:store_trace)
      Legion::Settings.with_overlay(extensions: { coldstart: { imprint_entropy_baseline: 0 } }) do
        expect { runner.ingest_file(file_path: memory_path) }.to raise_error(ArgumentError, /imprint_entropy_baseline/)
      end
    end

    it 'passes the configured weights to Memory and limits links without dropping traces' do
      writes = []
      allow(trace_client).to receive(:store_trace) do |**fields|
        writes << fields
        { trace_id: writes.size }
      end
      ingest = { confidence: 0.0, coactivation_limit: 2, sections: { architecture: { intensity: 0.9 } } }
      Legion::Settings.with_overlay(extensions: { coldstart: { ingest: ingest } }) do
        result = runner.ingest_file(file_path: memory_path, confidence: 1.0, coactivation_limit: 10)
        expect(result).to include(success: true, traces_stored: result[:traces_parsed])
        expect(writes[3]).to include(type: :semantic, confidence: 0.0, emotional_valence: 0.3, emotional_intensity: 0.9)
        expect(store).to have_received(:record_coactivation).with(4, 5)
        expect(store).not_to have_received(:record_coactivation).with(4, 6)
      end
    end

    it 'respects zero as a link opt-out and false as a storage opt-out' do
      allow(trace_client).to receive(:store_trace).and_return({ trace_id: 1 })
      expect(store).not_to receive(:record_coactivation)
      Legion::Settings.with_overlay(extensions: { coldstart: { ingest: { coactivation_limit: 0 } } }) do
        result = runner.ingest_file(file_path: memory_path)
        expect(result[:traces_stored]).to be_positive
        expect(runner.ingest_file(file_path: memory_path, store_traces: false)).to include(traces_stored: 0)
        expect(trace_client).to have_received(:store_trace).exactly(result[:traces_stored]).times
      end
    end

    it 'rejects invalid link limits before writing to Memory' do
      expect(trace_client).not_to receive(:store_trace)
      [-1, 1.5, 11, nil].each do |limit|
        Legion::Settings.with_overlay(extensions: { coldstart: { ingest: { coactivation_limit: limit } } }) do
          expect { runner.ingest_file(file_path: memory_path) }.to raise_error(ArgumentError, /coactivation_limit/)
        end
      end
    end

    it 'excludes rejected writes from the stored count and trace associations' do
      allow(trace_client).to receive(:store_trace).and_return({ success: false, stored: false })
      expect(store).not_to receive(:record_coactivation)
      expect(runner.ingest_file(file_path: memory_path)).to include(success: false, traces_stored: 0)
    end
  end

  describe '#ingest_directory' do
    it 'finds and parses files in a directory' do
      result = runner.ingest_directory(dir_path: fixture_dir, pattern: '*.md', store_traces: false)
      expect(result[:files_found]).to be >= 2
      expect(result[:total_parsed]).to be > 0
    end

    it 'returns error for missing directory' do
      result = runner.ingest_directory(dir_path: '/nonexistent/dir')
      expect(result[:error]).to eq('directory not found')
    end

    it 'lists processed files' do
      result = runner.ingest_directory(dir_path: fixture_dir, pattern: '*.md', store_traces: false)
      expect(result[:files]).to be_an(Array)
      expect(result[:files].any? { |f| f.include?('sample_memory') }).to be true
    end
  end

  describe '#preview_ingest' do
    it 'returns traces without storing' do
      result = runner.preview_ingest(file_path: memory_path)
      expect(result[:traces]).to be_an(Array)
      expect(result[:traces]).not_to be_empty
      expect(result[:file_type]).to eq(:memory)
    end

    it 'returns error for missing file' do
      result = runner.preview_ingest(file_path: '/nonexistent/file.md')
      expect(result[:error]).to eq('file not found')
    end
  end
end
