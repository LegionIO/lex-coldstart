# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/coldstart/client'

RSpec.describe 'Coldstart operation logs' do
  let(:bootstrap) { Legion::Extensions::Coldstart::Helpers::Bootstrap }
  let(:runner) { Legion::Extensions::Coldstart::Runners::Coldstart }
  let(:events) { [] }
  let(:logger) { Legion::Logging::TaggedLogger.new(segments: [:coldstart], level: :debug) }

  before do
    bootstrap.reset!
    bootstrap.verify_with { { containment: true, authority: true, privacy: true } }
    allow(Legion::Logging).to receive(:emit_tagged) { |level, text, **| events << [level, text] }
    allow(bootstrap).to receive(:log).and_return(logger)
    allow(bootstrap.instance).to receive(:log).and_return(logger)
    allow(runner).to receive(:log).and_return(logger)
  end

  after do
    bootstrap.verify_with { nil }
    bootstrap.reset!
  end

  it 'reports live readiness, runner timing and an actionable verification failure' do
    expect(runner.begin_imprint).to include(success: true, observation_count: 0)
    expect(runner.coldstart_progress).to include(firmware_loaded: true)
    expect(events).to include(
      [:debug, a_string_matching(/action=verify_firmware checks=.*elapsed_ms=\d/)],
      [:info, a_string_matching(/action=begin_imprint outcome=ready observations=0 elapsed_ms=\d/)],
      [:debug, a_string_including('action=coldstart_progress stage=imprinting active=true')]
    )

    bootstrap.verify_with { { containment: true, authority: false, privacy: true } }
    expect(runner.begin_imprint).to include(success: false, reason: :firmware_unavailable)
    expect(events).to include([:warn, a_string_including('reason=firmware_unavailable failed_checks=authority')])
  end

  it 'reports skipped storage and manual observations independently' do
    runner.begin_imprint
    expect(bootstrap.instance.accept_observation(event_id: 'a' * 64)).to include(recorded: false, reason: :storage_unavailable)
    expect(bootstrap.instance.record_observation).to include(observation_count: 1)
    expect(events).to include(
      [:warn, a_string_including('action=accept_observation status=skipped reason=storage_unavailable')],
      [:info, a_string_including('action=record_observation outcome=recorded observations=1')]
    )
  end

  it 'reports the decisions reached by the direct GAIA helpers' do
    imprint = Legion::Extensions::Coldstart::Helpers::Imprint
    reference = Legion::Extensions::Coldstart::Helpers::Reference
    allow(imprint).to receive(:log).and_return(logger)
    allow(reference).to receive(:log).and_return(logger)
    relationship = imprint.relationship(observations_count: 1, started_at: Time.now.utc)
    expect(imprint.initiative_context(imprint: relationship)).to include(calibration_state: :imprinting)
    expect(reference.candidates(scope: 'b' * 64, references: [:source], cues: ['sample'], matcher: ->(**) { [] })).to eq([])
    expect(events).to include(
      [:debug, a_string_including('action=relationship_imprint observations=1')],
      [:debug, a_string_including('action=initiative_context observations=1 stage=imprinting')],
      [:info, a_string_matching(/action=reference_candidates matched=0 selected=0 elapsed_ms=\d/)]
    )
  end
end
