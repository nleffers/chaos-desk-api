# Finds the user an emailed token was made for, before any tenant is set: password reset and
# invitations (record 0005). Rails' find_by_token_for can't be used directly, because its find_by
# runs before the tenant is set, so RLS would hide the user.
#
# The order record 0005 gives: the token's signature and expiry are checked first, and only then is
# the user ID inside it read. The by-ID lookup finds the user's company, the tenant is set, the user
# is loaded under RLS, and only then does the full check run, comparing what the token carries with
# the loaded user. Returns the user, or nil.
module TokenLookup
  extend ActiveSupport::Concern

  private
    def user_for_token(purpose, token)
      User.token_definitions.fetch(purpose).resolve_token(token) do |user_id|
        found = SignInLookup.by_id(user_id)
        next unless found

        Tenant.switch!(found.company_id)
        User.find_by(id: found.user_id)
      end
    end
end
