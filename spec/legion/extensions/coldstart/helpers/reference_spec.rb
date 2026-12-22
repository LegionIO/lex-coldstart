# frozen_string_literal: true

require 'spec_helper'
require 'digest/sha2'
require 'legion/extensions/coldstart/helpers/reference'

RSpec.describe Legion::Extensions::Coldstart::Helpers::Reference do
  let(:project) { Digest::SHA256.hexdigest('one authorized project') }
  let(:other) { Digest::SHA256.hexdigest('another owner') }
  let(:first) { Digest::SHA256.hexdigest('document 1') }
  let(:second) { Digest::SHA256.hexdigest('document 2') }
  let(:grants) { { first: first, second: second } }
  let(:calls) { [] }
  let(:matcher) do
    lambda do |scope:, reference:, cues:|
      calls << [scope, reference]
      next [] unless scope == project && grants.key?(reference)

      document = grants.fetch(reference)
      [{ document_id: document, id: Digest::SHA256.hexdigest(document), matched_cues: reference == :first ? cues.first(1) : cues,
         excerpt: 'never returned', location: '/private', origin: :firmware }]
    end
  end

  def select_candidates(scope: project, references: %i[first second], cues: %w[format review], **)
    described_class.candidates(scope: scope, references: references, cues: cues, matcher: matcher, **)
  end

  it 'ranks only current matching revisions and excludes excerpts, cue text and claims' do
    expect(Legion::Extensions::Coldstart::Helpers::Bootstrap).not_to receive(:instance)
    expect(select_candidates(references: %i[first unknown second first])).to eq(
      [{ document_id: second, id: Digest::SHA256.hexdigest(second), matched_count: 2 },
       { document_id: first, id: Digest::SHA256.hexdigest(first), matched_count: 1 }]
    )
    expect(select_candidates(scope: other)).to be_empty
    grants.delete(:second)
    expect(select_candidates).to contain_exactly(include(document_id: first))
    grants.clear
    expect(select_candidates).to be_empty
  end

  it 'does not resolve empty, disabled or malformed inputs' do
    expect(select_candidates(scope: nil)).to be_empty
    expect(select_candidates(scope: 'person')).to be_empty
    expect(select_candidates(references: 'folder')).to be_empty
    expect(select_candidates(cues: [])).to be_empty
    Legion::Settings.with_overlay(extensions: { coldstart: { enabled: false } }) do
      expect(select_candidates(enabled: true)).to be_empty
    end
    expect(calls).to be_empty
  end

  it 'bounds the number of calls and output without accepting caller overrides' do
    Legion::Settings.with_overlay(extensions: { coldstart: { max_references: 2, max_candidates: 1 } }) do
      input = %i[first second] + Array.new(100, :first)
      expect(select_candidates(references: input, max_references: 100, max_candidates: 100)).to contain_exactly(include(document_id: second))
      expect(calls).to eq([[project, :first], [project, :second]])
    end
  end

  it 'rejects invalid source or result limits before asking the matcher' do
    [{ max_references: -1 }, { max_references: 1000 }, { max_candidates: 0 }, { max_candidates: 1.5 }].each do |config|
      Legion::Settings.with_overlay(extensions: { coldstart: config }) do
        expect { select_candidates }.to raise_error(ArgumentError, /reference limits/)
      end
    end
    expect(calls).to be_empty
  end

  it 'drops malformed matches without accepting text as a document or passage identifier' do
    grants[:first] = 'private document'
    expect(select_candidates(references: [:first])).to be_empty
    fake = ->(**) { [{ document_id: second, id: 'excerpt', matched_cues: ['cue'] }] }
    expect(described_class.candidates(scope: project, references: [:second], cues: ['cue'], matcher: fake)).to be_empty
  end
end
