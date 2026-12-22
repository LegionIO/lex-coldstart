# frozen_string_literal: true

require 'legion/extensions/actors/once'

module Legion
  module Extensions
    module Coldstart
      module Actor
        class Imprint < Legion::Extensions::Actors::Once
          check_subtask false

          def runner_class(**)
            Legion::Extensions::Coldstart::Runners::Coldstart
          end

          def function(**)
            :begin_imprint
          end
        end
      end
    end
  end
end
