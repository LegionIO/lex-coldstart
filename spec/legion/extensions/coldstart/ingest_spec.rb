# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'legion/extensions/coldstart/ingest'

RSpec.describe Legion::Extensions::Coldstart::Ingest do
  subject(:ingest) { described_class.new }

  let(:fixture_dir) { File.expand_path('../../../fixtures', __dir__) }
  let(:memory_path) { File.join(fixture_dir, 'sample_memory.md') }
  let(:claude_path) { File.join(fixture_dir, 'sample_claude.md') }

  it 'parses a local MEMORY.md into ordinary attributed candidates without a storage client' do
    expect(Legion::Extensions::Coldstart::Helpers::Bootstrap).not_to receive(:instance)
    result = ingest.ingest_file(file_path: memory_path)
    expect(result).to include(success: true, file: memory_path, file_type: :memory, traces_stored: 0)
    expect(result[:traces_parsed]).to eq(result[:traces].size).and be_positive
    rules = result[:traces].select { |item| item[:heading_slug] == 'hard-rules' }
    expect(rules.size).to eq(2)
    expect(rules).to all(include(trace_type: :semantic, confidence: 0.7, source_file: memory_path, origin: :imprint))
  end

  it 'supports explicit preview and extraction without elevating a file to direct experience' do
    preview = ingest.preview_ingest(file_path: claude_path)
    expect(preview).to eq(ingest.ingest_file(file_path: claude_path, store_traces: false))
    expect(preview).to include(success: true, file_type: :claude_md, traces_stored: 0)
    expect(preview[:traces]).not_to be_empty
    expect(preview[:traces]).to all(include(origin: :imprint))
  end

  it 'refuses a persistence request before reading the source even with a memory plugin' do
    stub_const('Legion::Extensions::Agentic::Memory::Trace', Module.new)
    expect(Legion::Extensions::Agentic::Memory::Trace).not_to receive(:shared_store)
    expect(File).not_to receive(:open)
    [true, 'false', nil].each do |flag|
      expect(ingest.ingest_file(file_path: nil, store_traces: flag)).to include(
        success: false, error: :owner_required, traces_stored: 0, traces: []
      )
      expect(ingest.ingest_directory(dir_path: nil, store_traces: flag)).to include(
        success: false, error: :owner_required, total_stored: 0, traces: []
      )
    end
  end

  it 'reads configured weights while ignoring per-call score overrides' do
    config = { confidence: 0.0, sections: { architecture: { intensity: 0.9 } } }
    Legion::Settings.with_overlay(extensions: { coldstart: { ingest: config } }) do
      result = ingest.ingest_file(file_path: memory_path, confidence: 1.0)
      expect(result[:traces][3]).to include(trace_type: :semantic, confidence: 0.0, emotional_valence: 0.3, emotional_intensity: 0.9)
      expect(result[:traces_stored]).to eq(0)
    end
  end

  it 'reports missing files and directories' do
    expect(ingest.ingest_file(file_path: File.join(fixture_dir, 'missing.md'))).to include(success: false, error: 'file not found')
    expect(ingest.ingest_directory(dir_path: File.join(fixture_dir, 'missing'))).to include(success: false, error: 'directory not found')
  end

  it 'enumerates explicit matching files without storing or exposing extras' do
    result = ingest.ingest_directory(dir_path: fixture_dir, pattern: '*.md')
    expect(result).to include(success: true, files_found: 2, total_stored: 0, files: [claude_path, memory_path])
    expect(result[:total_parsed]).to eq(result[:traces].size).and be_positive
    expect(result[:traces].map { |t| t[:source_file] }.uniq).to eq([claude_path, memory_path])
  end

  it 'does not follow links to private files or directories or expand an escaping pattern' do
    Dir.mktmpdir do |root|
      dir = File.join(root, 'selected')
      Dir.mkdir(dir)
      Dir.mkdir(File.join(dir, 'nested'))
      source = File.join(root, 'MEMORY.md')
      File.write(source, 'outside')
      File.write(File.join(dir, 'nested', 'CLAUDE.md'), 'inside')
      File.symlink(source, File.join(dir, 'MEMORY.md'))
      File.symlink(root, File.join(dir, 'outside'))
      expect(ingest.ingest_file(file_path: File.join(dir, 'MEMORY.md'))[:success]).to be(false)
      expect(ingest.ingest_file(file_path: File.join(dir, 'outside', 'MEMORY.md'))[:success]).to be(false)
      expect(ingest.ingest_directory(dir_path: File.join(dir, 'outside', 'selected'))[:success]).to be(false)
      expect(ingest.ingest_directory(dir_path: dir, pattern: '../*.md')[:traces]).to be_empty
      expect(ingest.ingest_directory(dir_path: dir)[:traces]).to contain_exactly(include(content_payload: 'inside'))
    end
  end

  it 'accepts files below a symlinked platform temporary-directory prefix' do
    skip 'the default temporary directory has no symlinked prefix' if File.realpath(Dir.tmpdir) == File.expand_path(Dir.tmpdir)

    Dir.mktmpdir do |dir|
      path = File.join(dir, 'CLAUDE.md')
      File.write(path, '# Scratch notes')

      expect(ingest.ingest_file(file_path: path)).to include(success: true, file: path)
      expect(ingest.ingest_directory(dir_path: dir, pattern: 'CLAUDE.md')).to include(success: true, files_found: 1)
    end
  end

  it 'rejects oversized or invalid documents and does not report partial imports' do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'CLAUDE.md')
      ["\xff", "x\0y", 'x' * 11].each do |text|
        File.binwrite(path, text)
        Legion::Settings.with_overlay(extensions: { coldstart: { ingest: { max_file_bytes: 10 } } }) do
          expect(ingest.ingest_file(file_path: path, max_file_bytes: 100)).to include(success: false, error: :invalid_document, traces: [])
          expect(ingest.ingest_directory(dir_path: dir)).to include(success: false, error: :invalid_document, traces: [])
        end
      end
    end
  end

  it 'bounds files and directory entries by live settings independently' do
    %i[max_files max_entries].each do |key|
      Legion::Settings.with_overlay(extensions: { coldstart: { ingest: { key => 1 } } }) do
        expect(ingest.ingest_directory(dir_path: fixture_dir, pattern: '*.md')).to include(
          success: false, error: :limit_exceeded, traces: [], total_stored: 0
        )
      end
    end
  end

  it 'counts the candidate budget across the entire preview and rejects any partial result' do
    Legion::Settings.with_overlay(extensions: { coldstart: { ingest: { max_traces: 13 } } }) do
      expect(ingest.ingest_file(file_path: memory_path)).to include(success: true, traces_parsed: 13)
      expect(ingest.ingest_directory(dir_path: fixture_dir, pattern: '*.md')).to include(
        success: false, error: :invalid_document, traces: [], total_stored: 0
      )
    end
  end

  it 'rejects invalid bounds before extraction' do
    [{ max_files: 0 }, { max_file_bytes: 1.5 }, { max_entries: 1_000_000 }].each do |config|
      Legion::Settings.with_overlay(extensions: { coldstart: { ingest: config } }) do
        expect { ingest.ingest_file(file_path: memory_path) }.to raise_error(ArgumentError, /extensions.coldstart.ingest/)
      end
    end
  end
end
