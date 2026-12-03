# Each company's mail handle (api#50, decision A): the part of its inbound address that names it,
# e.g. support+acme@. Added nullable; the next migrations fill it in for existing companies and then
# make it required, the way strong_migrations asks for a column on a table that already has rows.
class AddHandleToCompanies < ActiveRecord::Migration[8.1]
  def change
    add_column :companies, :handle, :string
  end
end
