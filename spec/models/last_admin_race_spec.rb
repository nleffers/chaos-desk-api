require "rails_helper"

# Two admins demoting each other at the same moment (api#59): exactly one may succeed, or the
# company would be left with no admin. User#change_role! locks the company's row first, so the
# second waits for the first and then sees its change.
#
# Transactional tests pin one connection for the whole example and share it with every thread
# (Rails' pin_connection!), so two "concurrent" changes would run in one transaction and never
# contend for the lock. This group turns them off: the rows are committed, each thread borrows its
# own connection, and everything is deleted afterwards (as spec/tenancy/request_boundary_spec.rb
# does).
RSpec.describe "The last admin under concurrent changes" do
  self.use_transactional_tests = false

  let!(:company) { create_company!(name: "Race Co") }
  let!(:ann) { create_user!(company: company, email_address: "ann@race.test", role: "admin") }
  let!(:bob) { create_user!(company: company, email_address: "bob@race.test", role: "admin") }

  after do
    Tenant.switch!(company.id)
    User.where(company_id: company.id).delete_all
    Company.where(id: company.id).delete_all
    Tenant.switch!(nil)
  end

  # Each thread waits here, after taking the company lock and before checking for another admin, for
  # up to a second for the other thread to arrive. With the lock, the second thread is still waiting
  # for it, so the first gives up waiting and finishes alone. Without the lock, both arrive, both
  # see the other as an admin, and both demote: the bug this guards against.
  def meet_up_then_check
    arrivals = 0
    mutex = Mutex.new
    arrived = ConditionVariable.new
    allow_any_instance_of(User).to receive(:ensure_an_admin_remains!).and_wrap_original do |original, *args|
      mutex.synchronize do
        arrivals += 1
        arrived.broadcast
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 1
        while arrivals < 2
          left = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
          break if left <= 0

          arrived.wait(mutex, left)
        end
      end
      original.call(*args)
    end
  end

  def demote_in_own_thread(user_id)
    Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        Tenant.switch!(company.id)
        User.find(user_id).change_role!("agent")
        :demoted
      rescue User::LastActiveAdmin
        :refused
      ensure
        Tenant.switch!(nil)
      end
    end
  end

  it "lets exactly one of two admins demoting each other succeed" do
    meet_up_then_check

    results = [ demote_in_own_thread(ann.id), demote_in_own_thread(bob.id) ].map(&:value)

    expect(results).to contain_exactly(:demoted, :refused)
    Tenant.switch!(company.id)
    expect(User.active.admin.count).to eq 1
  end
end
