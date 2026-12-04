require "rails_helper"
require "net/http"

# The Prometheus metrics (api#58; config/initializers/metrics.rb).
RSpec.describe "Metrics", type: :request do
  include ActionMailbox::TestHelper

  def requests(labels)
    Metrics::REQUESTS.get(labels: labels)
  end

  def scrape(path = "/metrics")
    Rack::MockRequest.new(Metrics.app).get(path)
  end

  describe "request metrics" do
    it "counts and times each request by controller, action and status class" do
      labels = { controller: "Rails::HealthController", action: "show", status: "2xx" }
      count_before = requests(labels)
      sum_before = Metrics::REQUEST_DURATION.get(labels: labels)["sum"]

      get "/up"

      expect(requests(labels)).to eq(count_before + 1)
      expect(Metrics::REQUEST_DURATION.get(labels: labels)["sum"]).to be > sum_before
    end

    it "labels a refused request 4xx, and never by the record's ID or the path" do
      https!
      labels = { controller: "TicketsController", action: "show", status: "4xx" }
      before = requests(labels)

      get "/tickets/123456"

      expect(response).to have_http_status(:unauthorized)
      expect(requests(labels)).to eq(before + 1)
      expect(Metrics::REQUESTS.values.keys.flat_map(&:keys).uniq).to contain_exactly(:controller, :action, :status)
      expect(scrape.body).not_to include("123456")
    end

    it "gives an escaped exception the status Rails will answer with" do
      expect(Metrics.status_class(status: nil, exception: [ "ActiveRecord::RecordNotFound", "x" ])).to eq "4xx"
      expect(Metrics.status_class(status: nil, exception: [ "RuntimeError", "boom" ])).to eq "5xx"
      expect(Metrics.status_class(status: nil)).to eq "5xx"
      expect(Metrics.status_class(status: 201)).to eq "2xx"
    end
  end

  describe "the database gauges" do
    it "reads the ready jobs, the oldest one's age and the last inbound email" do
      SolidQueue::Job.create!(queue_name: "default", class_name: "MetricsSpecJob", arguments: "{}",
        scheduled_at: 3.minutes.ago, created_at: 3.minutes.ago)
      SolidQueue::ReadyExecution.update_all(created_at: 3.minutes.ago)
      inbound = create_inbound_email_from_mail(to: "support+acme@in.example.test", from: "zoe@example.test", subject: "Hi", body: "Hi")

      Metrics.refresh

      expect(Metrics::QUEUE_READY_JOBS.get).to eq SolidQueue::ReadyExecution.count
      expect(Metrics::QUEUE_READY_JOBS.get).to be >= 1
      expect(Metrics::QUEUE_OLDEST_READY_AGE.get).to be_within(5).of(180)
      expect(Metrics::LAST_INBOUND_EMAIL.get).to be_within(1).of(inbound.created_at.to_f)
      expect(Metrics::DATABASE_UP.get).to eq 1
    end

    it "reads 0 for the last inbound email until there's been one" do
      ActionMailbox::InboundEmail.delete_all
      Metrics::LAST_INBOUND_EMAIL.set(0)

      Metrics.refresh

      expect(Metrics::LAST_INBOUND_EMAIL.get).to eq 0
      expect(scrape.body).to include("chaosdesk_inbound_email_last_received_timestamp_seconds 0.0")
    end

    it "says 0 for the oldest age when nothing is waiting" do
      SolidQueue::ReadyExecution.delete_all

      Metrics.refresh

      expect(Metrics::QUEUE_READY_JOBS.get).to eq 0
      expect(Metrics::QUEUE_OLDEST_READY_AGE.get).to eq 0
    end

    it "still serves the request metrics when the database can't be read" do
      allow(SolidQueue::ReadyExecution).to receive(:count).and_raise(ActiveRecord::ConnectionNotEstablished)

      response = scrape

      expect(response.status).to eq 200
      expect(Metrics::DATABASE_UP.get).to eq 0
      expect(response.body).to include("chaosdesk_http_requests_total")
    end
  end

  describe "where the metrics are served" do
    it "serves the Prometheus text format at /metrics, and nothing else" do
      response = scrape

      expect(response.status).to eq 200
      expect(response.content_type).to start_with("text/plain")
      expect(response.body).to include("# TYPE chaosdesk_http_request_duration_seconds histogram")
      expect(response.body).to include("chaosdesk_metrics_database_up 1.0")
      expect(scrape("/").status).to eq 404
    end

    it "isn't part of the app, so Caddy can never route to it" do
      https!

      get "/metrics"

      expect(response).to have_http_status(:not_found)
      expect(response.body).not_to include("chaosdesk_")
    end

    it "runs on its own port, in its own thread" do
      port = TCPServer.open("127.0.0.1", 0) { |server| server.addr[1] }
      thread = Metrics.start_server(port)
      body = nil
      20.times do
        body = Net::HTTP.get(URI("http://127.0.0.1:#{port}/metrics"))
        break
      rescue Errno::ECONNREFUSED
        sleep 0.1
      end

      expect(thread.name).to eq "metrics-server"
      expect(body).to include("chaosdesk_queue_ready_jobs")
    ensure
      Rackup::Handler::WEBrick.shutdown
      thread&.join(5)
    end
  end
end
