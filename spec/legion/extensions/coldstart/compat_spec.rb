# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/coldstart'

RSpec.describe Legion::Extensions::Coldstart::Runners::Ingest do
  subject(:legacy) { Object.new.extend(described_class) }

  let(:directory) { File.expand_path('../../../fixtures', __dir__) }
  let(:path) { File.join(directory, 'sample_memory.md') }

  it 'retains the legacy required keywords and optional arguments on extended objects' do
    signatures = {
      preview_ingest:   [%i[keyreq file_path]],
      ingest_file:      [%i[keyreq file_path], %i[key store_traces]],
      ingest_directory: [%i[keyreq dir_path], %i[key pattern], %i[key store_traces]]
    }
    signatures.each do |name, params|
      method = legacy.method(name)
      expect(method.arity).to eq(1)
      expect(method.parameters[0...-1]).to eq(params)
      expect(method.parameters.last.first).to eq(:keyrest)
      expect { legacy.public_send(name) }.to raise_error(ArgumentError)
    end
  end

  it 'retains the historical require spelling without exposing a module target' do
    expect(described_class.methods(false)).to be_empty
    %i[preview_ingest ingest_file ingest_directory].each do |name|
      expect(described_class.respond_to?(name, true)).to be(false)
    end
    root = Gem.loaded_specs.fetch('lex-coldstart').full_gem_path
    expect(File).to exist(File.join(root, 'lib/legion/extensions/coldstart/runners/ingest.rb'))
    require 'legion/extensions/coldstart/runners/ingest'
    expect(described_class).to equal(Legion::Extensions::Coldstart::Compat::Ingest)
  end

  it 'returns exactly the previous preview keys using the bounded reader' do
    result = legacy.preview_ingest(file_path: path, extra: true)
    expect(result.keys).to contain_exactly(:success, :file, :file_type, :traces)
    expect(result).to include(success: true, file: path, file_type: :memory)
    expect(result[:traces]).to eq(Legion::Extensions::Coldstart::Ingest.new.preview_ingest(file_path: path)[:traces])
    expect(legacy.preview_ingest(file_path: 'missing.md')).to eq(success: false, file: 'missing.md', error: 'file not found')
  end

  it 'only permits an explicit opt-out of storage for the old import calls' do
    result = legacy.ingest_file(file_path: path, store_traces: false)
    expect(result).to include(success: true, file: path, file_type: :memory, traces_stored: 0)
    expect(result[:traces_parsed]).to eq(result[:traces].length).and be_positive
    summary = legacy.ingest_directory(dir_path: directory, pattern: 'sample_memory.md', store_traces: false)
    expect(summary).to eq(success: true, directory: directory, files_found: 1, total_parsed: result[:traces_parsed], total_stored: 0, files: [path])
  end

  it 'retains the selected source on missing-preview errors' do
    expect(legacy.ingest_file(file_path: 'absent.md', store_traces: false)).to eq(success: false, file: 'absent.md', error: 'file not found')
    expect(legacy.ingest_directory(dir_path: 'absent', store_traces: false)).to eq(success: false, directory: 'absent', error: 'directory not found')
  end

  it 'refuses a write before opening the source or instantiating a reader' do
    expect(Legion::Extensions::Coldstart::Ingest).not_to receive(:new)
    expect(File).not_to receive(:open)
    expect(Dir).not_to receive(:each_child)
    [{}, { store_traces: true }, { store_traces: nil }, { store_traces: 'false' }].each do |options|
      file = legacy.ingest_file(file_path: path, **options)
      expect(file).to include(success: false, traces_stored: 0, traces: [], error: include('--approve'))
      folder = legacy.ingest_directory(dir_path: directory, **options)
      expect(folder).to include(success: false, total_stored: 0, files_found: 0, files: [], error: include('preview PATH'))
    end
  end

  it 'never scans the implicit working directory selected by older clients' do
    expect(Legion::Extensions::Coldstart::Ingest).not_to receive(:new)
    expect(Dir).not_to receive(:each_child)
    [Dir.pwd, '.', '', '   ', nil].each do |selection|
      expect(legacy.ingest_directory(dir_path: selection, store_traces: false)).to include(
        success: false, total_parsed: 0, total_stored: 0, error: include('preview PATH')
      )
    end
  end
end
