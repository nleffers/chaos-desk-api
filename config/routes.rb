Rails.application.routes.draw do
  # Sign in (POST), who am I (GET), sign out (DELETE). Record 0005.
  resource :session, only: %i[ show create destroy ]
  # Company sign-up.
  resource :registration, only: :create
  # Password reset: ask for the email (POST), then set the new password with its token (PATCH).
  resource :password, only: %i[ create update ]
  # The signed-in company's tickets: the list, and one ticket with its conversation.
  # Agents open tickets and change their status and assignee (api#56).
  resources :tickets, only: %i[ index show create update ] do
    # An agent's reply (api#54).
    resources :messages, only: :create
  end
  # The company's people: the active ones for the assignee picker (api#56); admins change roles,
  # deactivate and reactivate (api#59).
  resources :users, only: %i[ index update ] do
    member do
      post :deactivate
      post :reactivate
    end
    # A user's sessions, for admins (api#60): list, end one, end all.
    resources :sessions, only: %i[ index destroy ], controller: "user_sessions" do
      delete "/", action: :destroy_all, on: :collection, as: :all
    end
  end
  # Invitations, admins only (api#57): the pending ones, invite, resend a fresh link, cancel.
  resources :invitations, only: %i[ index create destroy ] do
    post :resend, on: :member
  end
  # Accepting an invitation with its emailed token and a new password (api#57).
  resource :invitation_acceptance, only: :create
  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check

  # Readiness: 200 only if the app can query Postgres. The deploy script gates traffic on this.
  get "ready" => "readiness#show", as: :readiness_check

  # Defines the root path route ("/")
  # root "posts#index"
end
