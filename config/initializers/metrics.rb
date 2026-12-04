# Prometheus metrics for Grafana Cloud (api#58; record 0010). Alloy on each server scrapes them from
# a small metrics server on its own port (METRICS_PORT, 9394 on the servers). That port isn't
# published and Caddy never routes to it, so the metrics are reachable only on the Docker network.
#
# Defined here, not in lib/: initializers load once and are never reloaded, and reloading would
# replace the registry that holds the counts.
#
# Labels are chosen to stay well under the free plan's 10,000 series (record 0010): controller,
# action and the status class (2xx, 4xx, 5xx). Never IDs or full paths.
require "prometheus/client"
require "prometheus/middleware/exporter"
require "rackup/handler/webrick"

module Metrics
  REGISTRY = Prometheus::Client::Registry.new
  REQUEST_LABELS = %i[controller action status].freeze

  REQUESTS = REGISTRY.counter(
    :chaosdesk_http_requests_total,
    docstring: "Requests Rails handled, by controller, action and status class.",
    labels: REQUEST_LABELS
  )
  REQUEST_DURATION = REGISTRY.histogram(
    :chaosdesk_http_request_duration_seconds,
    docstring: "How long Rails took to handle a request, by controller, action and status class.",
    labels: REQUEST_LABELS
  )

  # Read from the database on each scrape. The Solid Queue and inbound-email tables aren't under
  # row-level security, so these need no tenant.
  QUEUE_READY_JOBS = REGISTRY.gauge(
    :chaosdesk_queue_ready_jobs,
    docstring: "Jobs in Solid Queue that are ready to run and waiting for a worker."
  )
  QUEUE_OLDEST_READY_AGE = REGISTRY.gauge(
    :chaosdesk_queue_oldest_ready_job_age_seconds,
    docstring: "How long the oldest ready job has waited; 0 when none are waiting."
  )
  # prometheus-client starts every metric without labels at 0, so this reads 0 until the first
  # inbound email: an alert on its age must treat 0 as "none yet", not as 1970.
  LAST_INBOUND_EMAIL = REGISTRY.gauge(
    :chaosdesk_inbound_email_last_received_timestamp_seconds,
    docstring: "When the last inbound email arrived, as a Unix time; 0 until the first one."
  )
  DATABASE_UP = REGISTRY.gauge(
    :chaosdesk_metrics_database_up,
    docstring: "1 if the last scrape could read the database, 0 if it couldn't."
  )

  # What answers any path other than /metrics.
  NOT_FOUND = ->(_env) { [ 404, { "content-type" => "text/plain" }, [ "Not found\n" ] ] }

  class << self
    # One request, from Rails' process_action.action_controller event.
    def record_request(event)
      payload = event.payload
      labels = { controller: payload[:controller].to_s, action: payload[:action].to_s, status: status_class(payload) }
      REQUESTS.increment(labels: labels)
      REQUEST_DURATION.observe(event.duration / 1000.0, labels: labels)
    end

    # The status was set unless an exception escaped the action. Then it's the status Rails will
    # answer with for that exception (404 for RecordNotFound, 500 for most others).
    def status_class(payload)
      status = payload[:status]
      if status.nil? && payload[:exception]
        status = ActionDispatch::ExceptionWrapper.status_code_for_exception(payload[:exception].first)
      end
      "#{(status || 500).to_i / 100}xx"
    end

    def refresh
      Rails.application.executor.wrap do
        QUEUE_READY_JOBS.set(SolidQueue::ReadyExecution.count)
        oldest = SolidQueue::ReadyExecution.minimum(:created_at)
        QUEUE_OLDEST_READY_AGE.set(oldest ? Time.current - oldest : 0)
        last_inbound = ActionMailbox::InboundEmail.maximum(:created_at)
        LAST_INBOUND_EMAIL.set(last_inbound.to_f) if last_inbound
      end
      DATABASE_UP.set(1)
    rescue ActiveRecord::ActiveRecordError => e
      # The request metrics are still worth serving when the database isn't.
      DATABASE_UP.set(0)
      Rails.logger.warn("Metrics: couldn't read the database: #{e.class}: #{e.message}")
    end

    # Serves /metrics, refreshing the database gauges first. Anything else is a 404.
    def app
      exporter = Prometheus::Middleware::Exporter.new(NOT_FOUND, registry: REGISTRY)
      lambda do |env|
        refresh if env["PATH_INFO"] == "/metrics"
        exporter.call(env)
      end
    end

    # In its own thread, beside Puma. config/puma.rb starts it once Puma has booted, so the job
    # workers, consoles and rake tasks never open the port.
    def start_server(port)
      Thread.new do
        Thread.current.name = "metrics-server"
        Rackup::Handler::WEBrick.run(
          app, Host: "0.0.0.0", Port: port, AccessLog: [],
          Logger: WEBrick::Log.new($stderr, WEBrick::BasicLog::WARN)
        )
      end
    end
  end
end

# Every controller action, in every environment: cheap, and specs can check it.
ActiveSupport::Notifications.subscribe("process_action.action_controller") do |event|
  Metrics.record_request(event)
end
