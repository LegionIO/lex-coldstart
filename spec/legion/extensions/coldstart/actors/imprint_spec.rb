# frozen_string_literal: true

require 'spec_helper'

# Standalone specs record the Once policy that the host DSL applies.
module Legion
  module Extensions
    module Actors
      class Once
        def self.check_subtask(value)
          define_method(:check_subtask?) { value }
        end
      end
    end
  end
end

$LOADED_FEATURES << 'legion/extensions/actors/once'
require 'legion/extensions/coldstart/actors/imprint'

RSpec.describe Legion::Extensions::Coldstart::Actor::Imprint do
  subject(:actor) { described_class.new }

  it 'uses the normal Once runner path without a follow-up task' do
    expect(described_class.superclass).to eq(Legion::Extensions::Actors::Once)
    expect(actor.runner_class).to eq(Legion::Extensions::Coldstart::Runners::Coldstart)
    expect(actor.function).to eq(:begin_imprint)
    expect(actor.check_subtask?).to be(false)
    expect(described_class.instance_methods(false)).not_to include(:use_runner?, :runner_function, :generate_task?)
  end

  it 'never treats source data or a reset as boot arguments' do
    expect(described_class.instance_methods(false)).not_to include(:args)
    expect(actor.runner_class.method(actor.function).parameters.map(&:first)).to eq([:keyrest])
  end
end
