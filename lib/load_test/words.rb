# Common English words the generated message bodies are made from (api#87). Real words rather
# than random letters, so Postgres compresses the bodies about as it would real email.
module LoadTest
  module Words
    ALL = %w[
      the be to of and a in that have it for not on with he as you do at this but his by from they
      we say her she or an will my one all would there their what so up out if about who get which
      go me when make can like time no just him know take people into year your good some could them
      see other than then now look only come its over think also back after use two how our work first
      well way even new want because any these give day most us order account email password reset
      ticket help please thanks thank hello hi team support problem issue question answer reply sent
      received payment invoice refund delivery shipping package tracking number address update change
      cancel subscription plan price charge card bank login sign error page app phone call message
      today tomorrow yesterday week month still again soon later sorry great sure right wrong broken
      working fixed waiting quick note attached screenshot details information customer service product
    ].freeze
  end
end
