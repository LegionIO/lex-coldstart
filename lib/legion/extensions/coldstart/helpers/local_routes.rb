# frozen_string_literal: true

module Legion
  module Extensions
    module Coldstart
      module Helpers
        # Inherit the hook so it is not itself registered as a runner method.
        module LocalRoutes
          def skip_routes(**) = public_instance_methods(false)
        end
      end
    end
  end
end
