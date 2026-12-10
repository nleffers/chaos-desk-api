# Summarises one k6 run (api#90) minute by minute, as Markdown tables, from the files run.sh left:
# <run>-k6.csv.gz (every request), <run>-cgroup.csv and <run>-db.csv (the bench every 5 seconds).
# k6's own summary is one number per endpoint for the whole run; this shows when things changed
# during a ramp.
#
#   ruby load_test/k6/per_minute.rb ~/.chaosdesk/bench/results/ramp-rate1.0-20261208T220000Z
#
# Standard library only, so it runs outside the app's bundle.
require "csv"
require "zlib"

module PerMinute
  ENDPOINTS = [
    "GET /tickets", "GET /tickets/:id", "GET /users", "POST /tickets/:id/messages",
    "PATCH /tickets/:id", "POST relay (new ticket)", "POST relay (reply)"
  ].freeze
  GB = 1024.0**3
  MB = 1024.0**2

  module_function

  def run(prefix)
    requests = read_requests("#{prefix}-k6.csv.gz")
    abort "no requests in #{prefix}-k6.csv.gz" if requests.empty?

    start = requests.map(&:first).min
    puts "## #{File.basename(prefix)}", ""
    print_requests(requests, start)
    print_cgroup(read_csv("#{prefix}-cgroup.csv"), start)
    print_db(read_csv("#{prefix}-db.csv"), start)
  end

  # [time, name, milliseconds, failed] for each request.
  def read_requests(path)
    Zlib::GzipReader.open(path) do |gz|
      CSV.new(gz, headers: true).filter_map do |row|
        next unless row["metric_name"] == "http_req_duration"

        [ row["timestamp"].to_i, row["name"], row["metric_value"].to_f, row["expected_response"] != "true" ]
      end
    end
  end

  def read_csv(path)
    File.exist?(path) ? CSV.read(path, headers: true, converters: :numeric) : []
  end

  def minute(time, start) = (time - start) / 60

  def print_requests(requests, start)
    puts "Requests: p95 in ms per endpoint, per minute from the start.", ""
    puts "| Minute | Requests/s | Failed | #{ENDPOINTS.join(' | ')} |"
    puts "|#{'---|' * (ENDPOINTS.size + 3)}"
    requests.group_by { |time, *| minute(time, start) }.sort.each do |minute, rows|
      by_name = rows.group_by { |_, name, *| name }
      cells = ENDPOINTS.map { |name| (times = by_name[name]) ? p95(times.map { |row| row[2] }).round.to_s : "" }
      puts "| #{minute} | #{(rows.size / 60.0).round(1)} | #{rows.count(&:last)} | #{cells.join(' | ')} |"
    end
    overall = ENDPOINTS.map { |name| p95(requests.select { |row| row[1] == name }.map { |row| row[2] }).round.to_s }
    puts "| **All** | #{(requests.size / ((requests.map(&:first).max - start + 1).to_f)).round(1)} | " \
      "#{requests.count(&:last)} | #{overall.join(' | ')} |", ""
  end

  # The limit is enforced in 100 ms periods (cpu.max), 10 a second.
  PERIODS_PER_SECOND = 10

  # CPU as a share of one core, from the differences between 5-second samples. Throttled is the
  # share of 100 ms periods in which the machine used up its core's worth and had to wait:
  # nr_throttled counts each such period once. Not throttled_usec, which Linux adds up per CPU, so
  # on the bench's 9 CPUs it can pass 100% of the time.
  def print_cgroup(rows, start)
    return puts("No cgroup samples.", "") if rows.empty?

    puts "The bench (cgroup): CPU as % of its one core; throttled as % of 100 ms periods; memory in GB; " \
      "anon is the processes' own memory; reads and writes that reached the disk, per second.", ""
    puts "| Minute | CPU % | Throttled % | Memory max | Anon max | OOM kills | Disk reads/s | Disk writes/s | Disk MB/s |"
    puts "|---|---|---|---|---|---|---|---|---|"
    rows.each_cons(2).group_by { |_, now| minute(now["t"], start) }.sort.each do |minute, pairs|
      seconds = pairs.sum { |before, now| now["t"] - before["t"] }.to_f
      cpu = pairs.sum { |before, now| now["cpu_usage_usec"] - before["cpu_usage_usec"] } / seconds / 10_000
      periods = pairs.sum { |before, now| now["nr_throttled"] - before["nr_throttled"] }
      throttled = 100.0 * periods / (seconds * PERIODS_PER_SECOND)
      kills = pairs.sum { |before, now| now["oom_kill"] - before["oom_kill"] }
      puts "| #{minute} | #{cpu.round} | #{throttled.round} | #{gb(pairs.map { |_, now| now['memory_current'] }.max)} | " \
        "#{gb(pairs.map { |_, now| now['anon'] }.max)} | #{kills} | #{disk(pairs, seconds)} |"
    end
    puts ""
  end

  def print_db(rows, start)
    return puts("No database samples.", "") if rows.empty?

    puts "Jobs and Postgres: the most waiting, the oldest wait in seconds, connections, the share of reads found in " \
      "Postgres's cache, and the temporary files queries wrote (a sort or hash bigger than work_mem).", ""
    puts "| Minute | Jobs waiting | Oldest job (s) | Connections | Active | Cache hits % | Temp files | Temp MB | Database GB |"
    puts "|---|---|---|---|---|---|---|---|---|"
    rows.each_cons(2).group_by { |_, now| minute(now["t"], start) }.sort.each do |minute, pairs|
      read = pairs.sum { |before, now| now["blks_read"] - before["blks_read"] }
      hit = pairs.sum { |before, now| now["blks_hit"] - before["blks_hit"] }
      hits = (read + hit).zero? ? "" : (100.0 * hit / (read + hit)).round(1)
      latest = pairs.last.last
      puts "| #{minute} | #{pairs.map { |_, now| now['jobs_ready'] }.max} | #{pairs.map { |_, now| now['oldest_ready_seconds'] }.max} | " \
        "#{pairs.map { |_, now| now['connections'] }.max} | #{pairs.map { |_, now| now['active'] }.max} | #{hits} | " \
        "#{change(pairs, 'temp_files')} | #{mb(change(pairs, 'temp_bytes'))} | #{gb(latest['database_bytes'])} |"
    end
    puts ""
  end

  # Disk reads and writes per second, and MB a second both ways: what an A1's block volume budget
  # is given in (api#98). Blank for runs from before sample.sh recorded them.
  def disk(pairs, seconds)
    reads, writes = change(pairs, "disk_rios"), change(pairs, "disk_wios")
    return " | | " unless reads && writes

    bytes = change(pairs, "disk_rbytes") + change(pairs, "disk_wbytes")
    "#{(reads / seconds).round} | #{(writes / seconds).round} | #{(bytes / seconds / MB).round(1)}"
  end

  # How much a counter went up over these sample pairs, or nil if the run didn't record it.
  def change(pairs, key)
    return nil if pairs.first.last[key].nil?

    pairs.sum { |before, now| now[key] - before[key] }
  end

  # The value 95% of the values are at or under (nearest rank). k6 interpolates between the two
  # nearest values, so its p95 can differ slightly.
  def p95(values)
    return 0 if values.empty?

    sorted = values.sort
    sorted[(0.95 * sorted.size).ceil - 1]
  end

  def gb(bytes) = (bytes / GB).round(2)
  def mb(bytes) = bytes && (bytes / MB).round(1)
end

abort "usage: ruby load_test/k6/per_minute.rb <results>/<run name>" unless ARGV.size == 1
PerMinute.run(File.expand_path(ARGV.first))
