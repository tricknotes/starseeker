class ActivitiesController < ApplicationController
  before_action :require_login, only: %i(starring)
  before_action :login_from_feed_token, only: %i(feed)

  def starring
    @user = current_user
    @star_events = @user.daily_star_events_by_followings
    @ranking = @star_events.starred_ranking
    @starred_by_me = @user.starred_repository_names(@ranking.map(&:first))
  rescue GithubGraphql::Unauthorized
    # Only logging in again gives the user a new token, and the link for that is
    # shown only to those who are logged out.
    logout
    redirect_to root_path, alert: 'GitHub no longer accepts your sign-in. Please sign in with GitHub again.'
  end

  def feed
    @star_events = @user.daily_star_events_by_followings
    @latest_event = @star_events.newly.first

    respond_to do |format|
      format.atom { logging_ua }
    end
  rescue GithubGraphql::Unauthorized
    # The feed cannot be built until the user logs in again, and a feed reader
    # keeps asking for it, so this must not be reported as a server error.
    head :unauthorized
  end

  private

  def login_from_feed_token
    return head :unauthorized if params[:token].blank?

    @user = User.find_by(username: params[:username], feed_token: params[:token])

    head :unauthorized unless @user
  end

  def logging_ua
    Rails.logger.info "[TRACK][UA - #{params[:controller]}##{params[:action]}] User#id=#{@user.id} - #{request.user_agent.inspect}"
  end
end
