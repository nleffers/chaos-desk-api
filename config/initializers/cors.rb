# Be sure to restart your server when you modify this file.

# CORS (records 0004 and 0005): tells the browser which origins may read the API's responses,
# with the session cookie. It doesn't stop a request from running; the Origin check in
# ApplicationController does that (CSRF). Both read config.x.allowed_origins, which each file in
# config/environments sets.

# Read more: https://github.com/cyu/rack-cors

Rails.application.config.middleware.insert_before 0, Rack::Cors do
  allow do
    # Full origins, scheme included, are compared exactly (no patterns, no "*").
    origins(*Rails.application.config.x.allowed_origins)

    resource "*",
      # Request headers allowed beyond the CORS-safelisted ones. The frontend sends JSON, and
      # Content-Type: application/json isn't safelisted.
      headers: %w[Content-Type],
      methods: %i[get post put patch delete options head],
      # Lets the browser send and receive the __Host-session cookie. Needs exact origins.
      credentials: true,
      # Seconds the browser may reuse a preflight answer (rack-cors' default, written out).
      max_age: 7200
  end
end
