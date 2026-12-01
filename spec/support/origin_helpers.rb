# The Origin check (app/controllers/concerns/origin_check.rb) refuses a write that doesn't carry an
# allowed Origin, as every browser write does. Request specs that write send the test
# environment's allowed origin (config/environments/test.rb) through these.
module OriginHelpers
  def allowed_origin
    Rails.configuration.x.allowed_origins.first
  end

  def allowed_origin_headers
    { "Origin" => allowed_origin }
  end
end

RSpec.configure do |config|
  config.include OriginHelpers, type: :request
end
