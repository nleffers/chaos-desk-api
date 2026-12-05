# Puts the tenant on every database connection as it's borrowed from the pool, and clears it
# when the connection goes back (record 0001). Rails may borrow a connection per query rather
# than per request, so this runs on every checkout, not once per request.
#
# The checkin reset runs while the thread's query cache is still attached to the connection, so
# Tenant.apply bypasses the cache; before api#70 every reset after the first came from memory
# and the idle connection kept its company.
#
# Connections pinned by transactional tests skip both callbacks: Rails hands the pinned
# connection back without running them. Specs that test these callbacks turn transactional
# tests off.
ActiveSupport.on_load(:active_record_postgresqladapter) do
  set_callback :checkout, :after do
    # If this fails, Rails discards the connection and the checkout raises: no connection is
    # handed out without the tenant set.
    Tenant.apply(self, Current.company_id)
  end

  set_callback :checkin, :before do
    Tenant.apply(self, nil)
  rescue ActiveRecord::ActiveRecordError => e
    # A broken connection can't be reset. Raising here would stop the pool taking the
    # connection back. The next checkout sets the tenant again anyway.
    Rails.logger.warn("Tenant reset on checkin failed: #{e.class}: #{e.message}")
  end
end
