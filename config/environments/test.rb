# The test environment is used exclusively to run your application's
# test suite. You never need to work with it otherwise. Remember that
# your test database is "scratch space" for the test suite and is wiped
# and recreated between test runs. Don't rely on the data there!

Rails.application.configure do
  # Settings specified here will take precedence over those in config/application.rb.

  # While tests run files are not watched, reloading is not necessary.
  config.enable_reloading = false

  # Eager loading loads your entire application. When running a single test locally,
  # this is usually not necessary, and can slow down your test suite. However, it's
  # recommended that you enable it in continuous integration systems to ensure eager
  # loading is working properly before deploying your code.
  config.eager_load = ENV["CI"].present?

  # Configure public file server for tests with cache-control for performance.
  config.public_file_server.headers = { "cache-control" => "public, max-age=3600" }

  # Show full error reports.
  config.consider_all_requests_local = true
  config.cache_store = :null_store

  # Render exception templates for rescuable exceptions and raise for other exceptions.
  config.action_dispatch.show_exceptions = :rescuable

  # Disable request forgery protection in test environment.
  config.action_controller.allow_forgery_protection = false

  # Store uploaded files on the local file system in a temporary directory.
  config.active_storage.service = :test

  # Tell Action Mailer not to deliver emails to the real world.
  # The :test delivery method accumulates sent emails in the
  # ActionMailer::Base.deliveries array.
  config.action_mailer.delivery_method = :test

  # Inbound mail's relay ingress (api#51); the ingress specs set its password.
  config.action_mailbox.ingress = :relay

  # Set host to be used by links generated in mailer templates.
  config.action_mailer.default_url_options = { host: "example.com" }

  # Browser origins allowed to call the API (see development.rb). A made-up HTTPS origin, so specs
  # never rely on localhost: development is the only environment that allows it.
  config.x.allowed_origins = [ "https://chaosdesk-app.example.test" ]

  # The sender, and where links in emails point (made up, like the origin above).
  config.x.mail_from = "ChaosDesk <no-reply@chaosdesk-mail.example.test>"
  config.x.app_url = "https://chaosdesk-app.example.test"

  # Replies (api#54): sent from <handle>@ the mail domain, answered to reply+<token>@ the inbound
  # domain (made up, like the rest).
  config.x.mail_domain = "chaosdesk-mail.example.test"
  config.x.inbound_domain = "in.example.test"

  # RecipientRedirect isn't registered in test; its spec calls it directly with these.
  config.x.mail_redirect_to = "staging-inbox@example.test"
  config.x.mail_allowlist = [ "allowed@example.test", "@team.example.test" ]

  # Print deprecation notices to the stderr.
  config.active_support.deprecation = :stderr

  # Raises error for missing translations.
  # config.i18n.raise_on_missing_translations = true

  # Annotate rendered view with file names.
  # config.action_view.annotate_rendered_view_with_filenames = true

  # Raise error when a before_action's only/except options reference missing actions.
  config.action_controller.raise_on_missing_callback_actions = true
end
