# Resend sends staging's and production's email (record 0005), through the resend gem's Action
# Mailer delivery method (config/environments/production.rb). The gem checks for the key when a
# mail is built, not at boot, so a process that never sends mail, like the one-off migrate
# container, boots without it.
Resend.api_key = ENV["RESEND_API_KEY"]
