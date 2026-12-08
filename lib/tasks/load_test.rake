# Load-test data (api#87; docs/traffic-model.md). Only ever against a throwaway database marked
# for load tests, as the tables' owner; LoadTest::Generator refuses anything else. In zsh, quote the
# task name: bin/rails 'load_test:generate[month]'.
namespace :load_test do
  desc "Fill an empty database marked for load tests with generated data: SIZE is tiny, month, year or three_years"
  task :generate, [ :size ] => :environment do |_task, args|
    LoadTest::Generator.new(size: LoadTest::Size.fetch(args.fetch(:size)), password: ENV["LOAD_TEST_PASSWORD"]).run
  rescue LoadTest::Generator::Refused, ArgumentError, KeyError => e
    abort "load_test:generate: #{e.message}"
  end

  desc "Check a database filled by load_test:generate at the same SIZE (needs APP_PASSWORD)"
  task :check, [ :size ] => :environment do |_task, args|
    LoadTest::Check.new(size: LoadTest::Size.fetch(args.fetch(:size))).run
  rescue LoadTest::Check::Failed, ArgumentError, KeyError => e
    abort "load_test:check: #{e.message}"
  end

  desc "Print JSON for the k6 load tests (api#89): each company's people's signed-in cookies and recent tickets"
  task agents: :environment do
    LoadTest::Agents.new.run
  rescue LoadTest::Agents::Refused => e
    abort "load_test:agents: #{e.message}"
  end
end
