# The admin console (api#61; decision J): commands run over SSH, inside a web container, usually
# through deploy/admin.sh. Each needs ADMIN_ACTOR (who's running it, for the audit log) and writes
# its audit row first. Admin::Console has the details.
namespace :admin do
  run = lambda do |&command|
    command.call(Admin::Console.new(actor: ENV["ADMIN_ACTOR"]))
  rescue Admin::Console::Refused, ActiveRecord::RecordNotFound, ArgumentError => e
    abort "admin: #{e.message}"
  end

  desc "List every company (admin console; needs ADMIN_ACTOR)"
  task companies: :environment do
    run.call { |console| console.companies }
  end

  desc "Show one company's people and live sessions (admin console; needs ADMIN_ACTOR)"
  task :company, [ :id ] => :environment do |_task, args|
    run.call { |console| console.company(args.fetch(:id)) }
  end

  desc "End all of a user's sessions (admin console; needs ADMIN_ACTOR)"
  task :end_sessions, [ :user_id ] => :environment do |_task, args|
    run.call { |console| console.end_sessions(args.fetch(:user_id)) }
  end
end
