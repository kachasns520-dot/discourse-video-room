# frozen_string_literal: true

module ::VideoRoom
  class Engine < ::Rails::Engine
    engine_name PLUGIN_NAME
    isolate_namespace VideoRoom
    config.autoload_paths << File.join(config.root, "lib")
  end
end
