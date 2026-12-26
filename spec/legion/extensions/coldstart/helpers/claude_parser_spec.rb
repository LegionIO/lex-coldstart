# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Legion::Extensions::Coldstart::Helpers::ClaudeParser do
  let(:fixture_dir) { File.expand_path('../../../../fixtures', __dir__) }
  let(:memory_path) { File.join(fixture_dir, 'sample_memory.md') }
  let(:claude_path) { File.join(fixture_dir, 'sample_claude.md') }

  def parse_fixture(path:, **)
    described_class.parse_document(content: File.read(path), file_path: path)
  end

  describe '.detect_file_type' do
    it 'detects MEMORY.md files' do
      expect(described_class.detect_file_type('/some/path/MEMORY.md')).to eq(:memory)
    end

    it 'detects CLAUDE.md files' do
      expect(described_class.detect_file_type('/some/path/CLAUDE.md')).to eq(:claude_md)
    end

    it 'returns :markdown for other files' do
      expect(described_class.detect_file_type('/some/path/README.md')).to eq(:markdown)
    end
  end

  describe '.classify_section' do
    it 'maps Hard Rules to ordinary knowledge' do
      expect(described_class.classify_section('Hard Rules')).to eq(:semantic)
    end

    it 'maps architecture sections to semantic' do
      expect(described_class.classify_section('Key Architecture Facts')).to eq(:semantic)
    end

    it 'maps gotchas to procedural' do
      expect(described_class.classify_section('CLI Gotchas')).to eq(:procedural)
    end

    it 'maps identity sections to identity' do
      expect(described_class.classify_section('Identity Auth Pattern')).to eq(:identity)
    end

    it 'defaults to semantic for unknown sections' do
      expect(described_class.classify_section('Random Stuff')).to eq(:semantic)
    end

    it 'maps development sections to procedural' do
      expect(described_class.classify_section('Development')).to eq(:procedural)
    end

    it 'maps API sections to procedural' do
      expect(described_class.classify_section('REST API Routes')).to eq(:procedural)
    end
  end

  describe 'trace settings' do
    it 'applies partial overrides on the next parse while preserving recognized headings and firmware safeguards' do
      ingest = {
        default_trace_type: 'procedural', confidence: 0,
        sections: {
          default:      { valence: -0.3 },
          gotchas:      { intensity: 0.0 },
          architecture: { valence: 0.0 },
          dependencies: { valence: 0.8 },
          hard_rules:   { valence: 1.0, intensity: 0.6 }
        }
      }
      Legion::Settings.with_overlay(extensions: { coldstart: { ingest: ingest } }) do
        traces = parse_fixture(path: memory_path)
        expect(traces.first).to include(trace_type: :procedural, confidence: 0, emotional_valence: -0.3, emotional_intensity: 0.3)
        expect(traces.find { |row| row[:heading_slug] == 'hard-rules' }).to include(
          trace_type: :semantic, confidence: 0, emotional_valence: 0.0, emotional_intensity: 0.6
        )
        expect(traces.find { |row| row[:heading_slug] == 'key-architecture-facts' }).to include(
          trace_type: :semantic, emotional_valence: 0.0, emotional_intensity: 0.4
        )
        expect(traces.find { |row| row[:heading_slug] == 'cli-gotchas' }).to include(
          trace_type: :procedural, emotional_valence: -0.4, emotional_intensity: 0.0
        )
        expect(described_class.classify_valence('Dependencies')).to eq(valence: 0.8, intensity: 0.3)
        expect(described_class.classify_section('Other notes')).to eq(:procedural)
        expect(described_class.classify_section('Identity Auth Pattern')).to eq(:identity)
      end
      expect(parse_fixture(path: memory_path).first).to include(trace_type: :semantic, confidence: 0.7, emotional_valence: 0.1)
      expect(described_class.classify_valence('CLI Gotchas')).to eq(valence: -0.4, intensity: 0.5)
    end

    it 'prevents an unrecognized section from becoming firmware or an unsupported trace type' do
      [:firmware, 'firmware', 'invalid', nil].each do |type|
        Legion::Settings.with_overlay(extensions: { coldstart: { ingest: { default_trace_type: type } } }) do
          expect { parse_fixture(path: memory_path) }.to raise_error(ArgumentError, /default_trace_type/)
        end
      end
    end

    it 'rejects invalid and nonfinite weights before returning trace candidates' do
      [
        { confidence: 1.1 }, { confidence: -1 }, { confidence: false },
        { sections: { default: { valence: Float::NAN } } },
        { sections: { architecture: { valence: -1.1 } } },
        { sections: { gotchas: { intensity: Float::INFINITY } } },
        { sections: { hard_rules: { intensity: -0.5 } } }
      ].each do |ingest|
        Legion::Settings.with_overlay(extensions: { coldstart: { ingest: ingest } }) do
          expect { parse_fixture(path: memory_path) }.to raise_error(ArgumentError, /extensions.coldstart.ingest/)
        end
      end
    end
  end

  describe '.split_sections' do
    it 'splits on ## headers' do
      content = "## First\nline1\n## Second\nline2\n"
      sections = described_class.split_sections(content)
      expect(sections.size).to eq(2)
      expect(sections[0][:heading]).to eq('First')
      expect(sections[1][:heading]).to eq('Second')
    end

    it 'creates slugs from headings' do
      content = "## Key Architecture Facts\nstuff\n"
      sections = described_class.split_sections(content)
      expect(sections[0][:heading_slug]).to eq('key-architecture-facts')
    end

    it 'skips empty sections' do
      content = "## Empty\n\n## HasContent\nreal stuff\n"
      sections = described_class.split_sections(content)
      expect(sections.size).to eq(1)
      expect(sections[0][:heading]).to eq('HasContent')
    end
  end

  describe '.extract_items' do
    it 'extracts bullet points as individual items' do
      body = "- first item\n- second item\n- third item\n"
      items = described_class.extract_items(body)
      expect(items).to eq(['first item', 'second item', 'third item'])
    end

    it 'merges continuation lines into bullets' do
      body = "- first item\n  continued here\n- second item\n"
      items = described_class.extract_items(body)
      expect(items.size).to eq(2)
      expect(items[0]).to include('continued here')
    end

    it 'keeps code blocks as single items' do
      body = "- before\n```ruby\ncode here\nmore code\n```\n- after\n"
      items = described_class.extract_items(body)
      expect(items.any? { |i| i.include?('code here') }).to be true
    end

    it 'handles paragraphs' do
      body = "This is a paragraph\nwith continuation.\n\nAnother paragraph.\n"
      items = described_class.extract_items(body)
      expect(items.size).to eq(2)
    end
  end

  describe '.extract_inline_tags' do
    it 'extracts backtick terms' do
      tags = described_class.extract_inline_tags('Uses `legion-transport` for messaging')
      expect(tags).to include('legion-transport')
    end

    it 'extracts bold terms' do
      tags = described_class.extract_inline_tags('The **Runner** processes tasks')
      expect(tags).to include('runner')
    end

    it 'rejects very short or very long tags' do
      tags = described_class.extract_inline_tags("`x` and `a_very_long_tag_#{'x' * 60}`")
      expect(tags).to be_empty
    end
  end

  describe '.parse_document' do
    let(:document) { "## One\n- first\n## Two\n- second\n" }

    it 'enforces the current configured limit across sections even when a caller offers a larger allowance' do
      Legion::Settings.with_overlay(extensions: { coldstart: { ingest: { max_traces: 1 } } }) do
        expect(described_class.parse_document(content: document, file_path: memory_path)).to be_nil
        expect(described_class.parse_document(content: document, file_path: memory_path, max_traces: nil)).to be_nil
        expect(described_class.parse_document(content: document, file_path: memory_path, max_traces: 2)).to be_nil
      end
      expect(described_class.parse_document(content: document, file_path: memory_path).size).to eq(2)
    end

    it 'accepts exactly the remaining count and keeps zero exhausted without returning a partial preview' do
      expect(described_class.parse_document(content: document, file_path: memory_path, max_traces: 2).size).to eq(2)
      expect(described_class.parse_document(content: document, file_path: memory_path, max_traces: 1)).to be_nil
      expect(described_class.parse_document(content: document, file_path: memory_path, max_traces: 0)).to be_nil
      expect(described_class.parse_document(content: '', file_path: memory_path, max_traces: 0)).to eq([])
    end

    it 'rejects a negative or noninteger remaining count' do
      [-1, 0.5, '2', false].each do |value|
        expect { described_class.parse_document(content: document, file_path: memory_path, max_traces: value) }.to raise_error(ArgumentError, /max_traces/)
      end
    end

    it 'checks the configured bound independently of a valid caller allowance' do
      [0, 1.5, 4097].each do |value|
        Legion::Settings.with_overlay(extensions: { coldstart: { ingest: { max_traces: value } } }) do
          expect { described_class.parse_document(content: document, file_path: memory_path, max_traces: 1) }.to raise_error(
            ArgumentError, /extensions.coldstart.ingest.max_traces/
          )
        end
      end
    end

    it 'parses a MEMORY.md file into traces' do
      traces = parse_fixture(path: memory_path)
      expect(traces).to be_an(Array)
      expect(traces).not_to be_empty
    end

    it 'keeps Hard Rules as ordinary attributed text' do
      traces = parse_fixture(path: memory_path)
      rules = traces.select { |t| t[:heading_slug] == 'hard-rules' }
      expect(rules).to all(include(trace_type: :semantic, origin: :imprint))
      expect(rules.first[:content_payload]).to include('production data')
    end

    it 'assigns procedural type to gotchas' do
      traces = parse_fixture(path: memory_path)
      procedural = traces.select { |t| t[:trace_type] == :procedural }
      expect(procedural).not_to be_empty
      expect(procedural.any? { |t| t[:content_payload].include?('Thor') }).to be true
    end

    it 'assigns identity type to identity sections' do
      traces = parse_fixture(path: memory_path)
      identity = traces.select { |t| t[:trace_type] == :identity }
      expect(identity).not_to be_empty
    end

    it 'attributes MEMORY.md to the file import' do
      traces = parse_fixture(path: memory_path)
      expect(traces).to all(include(origin: :imprint))
    end

    it 'does not present CLAUDE.md as a direct experience' do
      traces = parse_fixture(path: claude_path)
      expect(traces).to all(include(origin: :imprint))
    end

    it 'does not award certainty based on a heading' do
      traces = parse_fixture(path: memory_path)
      expect(traces).to all(include(confidence: 0.7))
    end

    it 'includes source_file in each trace' do
      traces = parse_fixture(path: memory_path)
      expect(traces.all? { |t| t[:source_file] == memory_path }).to be true
    end

    it 'includes domain tags' do
      traces = parse_fixture(path: memory_path)
      expect(traces.all? { |t| t[:domain_tags].is_a?(Array) && !t[:domain_tags].empty? }).to be true
    end

    it 'parses a CLAUDE.md file into traces' do
      traces = parse_fixture(path: claude_path)
      expect(traces).not_to be_empty
      semantic = traces.select { |t| t[:trace_type] == :semantic }
      expect(semantic).not_to be_empty
    end
  end

  describe '.skip_path?' do
    it 'skips _deprecated paths' do
      expect(described_class.skip_path?('/foo/_deprecated/CLAUDE.md')).to be true
    end

    it 'skips references paths' do
      expect(described_class.skip_path?('/foo/references/CLAUDE.md')).to be true
    end

    it 'allows normal paths' do
      expect(described_class.skip_path?('/foo/lex-memory/CLAUDE.md')).to be false
    end
  end
end
