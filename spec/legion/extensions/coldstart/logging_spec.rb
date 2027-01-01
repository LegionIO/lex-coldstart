# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/coldstart/client'
require 'tmpdir'

RSpec.describe 'Coldstart operation logs' do
  let(:bootstrap) { Legion::Extensions::Coldstart::Helpers::Bootstrap }
  let(:runner) { Legion::Extensions::Coldstart::Runners::Coldstart }

  around do |example|
    Dir.mktmpdir do |directory|
      @log_path = File.join(directory, 'coldstart.log')
      Legion::Logging.setup(level: 'debug', format: :text, async: false, log_file: @log_path, log_stdout: false, color: false)
      example.run
    ensure
      Legion::Logging.setup(level: 'fatal', format: :text, async: false, log_file: File::NULL, log_stdout: false, color: false)
      Legion::Logging.exception_writer = ->(_event, **) {}
    end
  end

  before do
    bootstrap.reset!
    bootstrap.verify_with { { containment: true, authority: true, privacy: true } }
  end

  after do
    bootstrap.verify_with { nil }
    bootstrap.reset!
  end

  it 'reports live readiness, runner timing and an actionable verification failure' do
    expect(runner.begin_imprint).to include(success: true, observation_count: 0)
    expect(runner.coldstart_progress).to include(firmware_loaded: true)
    output = File.read(@log_path)
    expect(output).to include('action=verify_firmware checks=')
    expect(output).to include('action=begin_imprint outcome=ready observations=0 elapsed_ms=')
    expect(output).to include('action=coldstart_progress stage=imprinting active=true')

    bootstrap.verify_with { { containment: true, authority: false, privacy: true } }
    expect(runner.begin_imprint).to include(success: false, reason: :firmware_unavailable)
    expect(File.read(@log_path)).to include('reason=firmware_unavailable failed_checks=authority')
  end

  it 'reports skipped storage and manual observations independently' do
    runner.begin_imprint
    expect(bootstrap.instance.accept_observation(event_id: 'a' * 64)).to include(recorded: false, reason: :storage_unavailable)
    expect(bootstrap.instance.record_observation).to include(observation_count: 1)
    output = File.read(@log_path)
    expect(output).to include('action=accept_observation status=skipped reason=storage_unavailable')
    expect(output).to include('action=record_observation outcome=recorded observations=1')
  end

  it 'reports the decisions reached by the direct GAIA helpers' do
    imprint = Legion::Extensions::Coldstart::Helpers::Imprint
    reference = Legion::Extensions::Coldstart::Helpers::Reference
    relationship = imprint.relationship(observations_count: 1, started_at: Time.now.utc)
    expect(imprint.initiative_context(imprint: relationship)).to include(calibration_state: :imprinting)
    expect(reference.candidates(scope: 'b' * 64, references: [:source], cues: ['sample'], matcher: ->(**) { [] })).to eq([])
    output = File.read(@log_path)
    expect(output).to include('action=relationship_imprint observations=1')
    expect(output).to include('action=initiative_context observations=1 stage=imprinting')
    expect(output).to include('action=reference_candidates matched=0 selected=0 elapsed_ms=')
  end
end
