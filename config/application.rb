require_relative "boot"

require "rails"
# Pick the frameworks you want:
require "active_model/railtie"
require "active_job/railtie"
require "active_record/railtie"
# require "active_storage/engine"
require "action_controller/railtie"
require "action_mailer/railtie"
# require "action_mailbox/engine"
# require "action_text/engine"
require "action_view/railtie"
# require "action_cable/engine"
require "rails/test_unit/railtie"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

module RailsdavApp
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w[assets tasks])

    # Middleware is loaded manually via require_relative in config/initializers/card_dav.rb
    Rails.autoloaders.main.ignore(Rails.root.join("app/middleware"))

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # The zone whose calendar day goes into the notes of auto-captured callers.
    config.time_zone = ENV.fetch("TIME_ZONE", "UTC")

    # The language used when neither the user nor the browser asks for another
    # one we have.
    config.i18n.available_locales = %i[en it]
    config.i18n.default_locale = ENV["DEFAULT_LOCALE"].presence || :en
    config.i18n.fallbacks = [:en]
    # config.eager_load_paths << Rails.root.join("extras")
  end
end
