require "active_support/core_ext/integer/time"

Rails.application.configure do
  # Prepare the ingress controller used to receive mail
  # The Email Worker posts each raw email here (api#51, api#52). Its password is
  # RAILS_INBOUND_EMAIL_PASSWORD, a required deploy input, and raw emails go in the storage volume
  # the web slots and the worker share (deploy/app/compose.yaml).
  config.action_mailbox.ingress = :relay

  # Settings specified here will take precedence over those in config/application.rb.

  # Code is not reloaded between requests.
  config.enable_reloading = false

  # Eager load code on boot for better performance and memory savings (ignored by Rake tasks).
  config.eager_load = true

  # Full error reports are disabled.
  config.consider_all_requests_local = false

  # Cache assets for far-future expiry since they are all digest stamped.
  config.public_file_server.headers = { "cache-control" => "public, max-age=#{1.year.to_i}" }

  # Enable serving of images, stylesheets, and JavaScripts from an asset server.
  # config.asset_host = "http://assets.example.com"

  # Store uploaded files on the local file system (see config/storage.yml for options).
  config.active_storage.service = :local

  # Assume all access to the app is happening through a SSL-terminating reverse proxy.
  # Caddy handles HTTPS. This also marks every request as HTTPS before force_ssl (below) checks it,
  # so force_ssl never redirects. The deploy script's readiness check relies on that: it calls
  # /ready over plain HTTP on the Docker network, past Caddy, and needs a 200, not a 301 (api#8).
  config.assume_ssl = true

  # Force all access to the app over SSL, use Strict-Transport-Security, and use secure cookies.
  config.force_ssl = true

  # Skip http-to-https redirect for the default health check endpoint.
  # config.ssl_options = { redirect: { exclude: ->(request) { request.path == "/up" } } }

  # Log to STDOUT, tagging each line with the request id and request.remote_ip: the visitor's
  # address as Rails works it out behind Caddy, which rate limits and sessions use. The deploy
  # script's smoke test reads this tag to check it isn't Caddy's address (api#8).
  config.log_tags = [ :request_id, :remote_ip ]
  config.logger   = ActiveSupport::TaggedLogging.logger(STDOUT)

  # Change to "debug" to log everything (including potentially personally-identifiable information!).
  config.log_level = ENV.fetch("RAILS_LOG_LEVEL", "info")

  # Prevent health checks from clogging up the logs.
  config.silence_healthcheck_path = "/up"

  # Don't log any deprecations.
  config.active_support.report_deprecations = false

  # Replace the default in-process memory cache store with a durable alternative.
  config.cache_store = :solid_cache_store

  # Replace the default in-process and non-durable queuing backend for Active Job.
  config.active_job.queue_adapter = :solid_queue

  # Ignore bad email addresses and do not raise email delivery errors.
  # Set this to true and configure the email server for immediate delivery to raise delivery errors.
  # config.action_mailer.raise_delivery_errors = false

  # Set host to be used by links generated in mailer templates.
  config.action_mailer.default_url_options = { host: "example.com" }

  # Specify outgoing SMTP server. Remember to add smtp/* credentials via bin/rails credentials:edit.
  # config.action_mailer.smtp_settings = {
  #   user_name: Rails.application.credentials.dig(:smtp, :user_name),
  #   password: Rails.application.credentials.dig(:smtp, :password),
  #   address: "smtp.example.com",
  #   port: 587,
  #   authentication: :plain
  # }

  # Enable locale fallbacks for I18n (makes lookups for any locale fall back to
  # the I18n.default_locale when a translation cannot be found).
  config.i18n.fallbacks = true

  # Do not dump schema after migrations.
  config.active_record.dump_schema_after_migration = false

  # Only use :id for inspections in production.
  config.active_record.attributes_for_inspect = [ :id ]

  # Browser origins allowed to call the API (see development.rb). Staging and production both run
  # this file, so the list comes from the server's env file as comma-separated exact origins, e.g.
  # ALLOWED_ORIGINS=https://staging-chaosdesk-app.nleffers.dev
  # Required: every production-mode boot, the one-off migrate container included, fails here
  # without it, instead of the app starting and refusing every browser call.
  config.x.allowed_origins = ENV.fetch("ALLOWED_ORIGINS").split(",").map(&:strip).reject(&:empty?)
  raise "ALLOWED_ORIGINS is set but lists no origins" if config.x.allowed_origins.empty?

  # Email goes out through Resend (config/initializers/resend.rb holds the API key). The sender and
  # where links in emails point differ between staging and production, so they come from the
  # server's env file too, and are required the same way, e.g.
  # MAIL_FROM="ChaosDesk <no-reply@staging-chaosdesk-mail.nleffers.dev>"
  # APP_URL=https://staging-chaosdesk-app.nleffers.dev
  config.action_mailer.delivery_method = :resend
  config.x.mail_from = ENV.fetch("MAIL_FROM")
  config.x.app_url = ENV.fetch("APP_URL")

  # Replies (api#54): sent from <handle>@MAIL_DOMAIN, answered to reply+<token>@INBOUND_DOMAIN,
  # which only accepts mail on that domain. Both differ per environment and are required, e.g.
  # MAIL_DOMAIN=staging-chaosdesk-mail.nleffers.dev
  # INBOUND_DOMAIN=staging-chaosdesk-in.nleffers.dev
  config.x.mail_domain = ENV.fetch("MAIL_DOMAIN")
  config.x.inbound_domain = ENV.fetch("INBOUND_DOMAIN")

  # Staging never emails real people: RecipientRedirect sends mail for anyone off the allowlist to
  # MAIL_REDIRECT_TO instead. It's on unless MAIL_DELIVER_TO_ANYONE=true, which only production
  # sets, so a setting forgotten on staging still leaves it protected (record 0004).
  config.x.mail_redirect_to = ENV["MAIL_REDIRECT_TO"].presence
  config.x.mail_allowlist = ENV.fetch("MAIL_ALLOWLIST", "").split(",").map { |entry| entry.strip.downcase }.reject(&:empty?)
  config.action_mailer.interceptors = [ "RecipientRedirect" ] unless ENV["MAIL_DELIVER_TO_ANYONE"] == "true"

  # Enable DNS rebinding protection and other `Host` header attacks.
  # config.hosts = [
  #   "example.com",     # Allow requests from example.com
  #   /.*\.example\.com/ # Allow requests from subdomains like `www.example.com`
  # ]
  #
  # Skip DNS rebinding protection for the default health check endpoint.
  # config.host_authorization = { exclude: ->(request) { request.path == "/up" } }
end
