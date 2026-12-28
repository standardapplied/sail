/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import java.util.List;
import java.util.Optional;

/** Builds the immutable route table served by {@link MessagingRouter}. */
final class MessagingRoutes {

  private static final String GET = "GET";
  private static final String POST = "POST";
  private static final String PUT = "PUT";
  private static final String PATCH = "PATCH";
  private static final String DELETE = "DELETE";

  private static final String CHANNEL = "/v1/channels/{channel}";
  private static final String THREAD = "/v1/threads/{thread}";
  private static final String INBOX = "/v1/inbox";

  private MessagingRoutes() {}

  static List<Route<MessagingEndpoints.Endpoint>> table(
      MessagingEndpoints endpoints,
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      Environments environments,
      Optional<TerminalTickets> terminal,
      Optional<ai.singlr.sail.runner.RemoteTerminalRelay> remoteTerminal,
      GuidedSignInManager guidedSignInManager) {
    var server = new ServerEndpoints(stores.db(), stores.streamLog(), stores.clock());
    var company =
        new CompanyEndpoints(
            stores.fdes(),
            stores.channels(),
            stores.streamLog(),
            stores.runners(),
            !(turns.computers() instanceof NoComputers));
    var menu = new ChannelMenuEndpoints(stores, turns);
    var computer = new ComputerEndpoints(stores, turns, terminal, remoteTerminal);
    var guidedSignIn =
        new GuidedSignInEndpoint(stores, turns, computer.computers(), guidedSignInManager);
    var task = new TaskEndpoints(stores.tasks(), stores.board());
    var inbox = new InboxEndpoints(stores.inbox());
    var environment = new EnvironmentEndpoints(environments, environments.named().store());
    var template = new TemplateEndpoints(environments, terminal);
    var queue = new ThreadQueueEndpoints(stores, turns);
    var scale = new ScaleEndpoints(stores);
    var ofTemplate = CHANNEL + "/environment/template";
    var membership = Gate.MEMBERSHIP;
    var writes = Gate.MEMBERSHIP_WRITES;
    return List.of(
        route(GET, "/v1/me", membership, endpoints::me),
        route(PATCH, "/v1/server", Gate.PEOPLE, server::updateServer),
        route(GET, "/v1/server/logo", membership, server::serverLogo),
        route(PUT, "/v1/server/logo", Gate.PEOPLE, server::putServerLogo),
        route(DELETE, "/v1/server/logo", Gate.PEOPLE, server::deleteServerLogo),
        route(GET, "/v1/people", membership, company::people),
        route(GET, "/v1/company/agents", membership, company::agents),
        route(GET, "/v1/company/agents/{id}", membership, company::agent),
        route(POST, "/v1/agents/{harness}:sign-in-ticket", Gate.TERMINAL, computer::signInTicket),
        route(POST, "/v1/agents/{harness}/sign-in", writes, guidedSignIn::start),
        route(GET, "/v1/agents/{harness}/sign-in/{id}", membership, guidedSignIn::status),
        route(POST, "/v1/agents/{harness}/sign-in/{id}/code", writes, guidedSignIn::submitCode),
        route(DELETE, "/v1/agents/{harness}/sign-in/{id}", writes, guidedSignIn::cancel),
        route(GET, "/v1/tasks", membership, task::tasks),
        route(GET, "/v1/threads", membership, scale::allThreads),
        route(GET, "/v1/running", membership, computer::running),
        route(GET, "/v1/search", membership, scale::search),
        route(GET, "/v1/terminals", membership, computer::terminals),
        route(POST, "/v1/channels", writes, endpoints::createChannel),
        route(POST, CHANNEL + ":read", membership, endpoints::readChannel),
        route(
            POST,
            CHANNEL + ":archive",
            Gate.PEOPLE,
            afterMemberChange(menu::archiveChannel, environments)),
        route(
            POST, CHANNEL + ":leave", writes, afterMemberChange(menu::leaveChannel, environments)),
        route(PATCH, CHANNEL, writes, endpoints::updateChannel),
        route(PUT, CHANNEL + "/notifications", writes, menu::setChannelNotifications),
        route(PUT, CHANNEL + "/pin", writes, menu::setChannelPin),
        route(GET, CHANNEL + "/members", membership, company::members),
        route(GET, CHANNEL + "/candidates", writes, endpoints::candidates),
        route(POST, CHANNEL + "/members", writes, endpoints::addMember),
        route(
            DELETE,
            CHANNEL + "/members/{id}",
            writes,
            afterMemberChange(endpoints::removeMember, environments)),
        route(GET, CHANNEL + "/threads", membership, endpoints::threads),
        route(POST, CHANNEL + "/threads", writes, endpoints::createThread),
        route(GET, CHANNEL + "/board", membership, task::board),
        route(GET, CHANNEL + "/environment", membership, environment::read),
        route(PUT, CHANNEL + "/environment", writes, environment::change),
        route(PUT, CHANNEL + "/template", writes, environment::assignTemplate),
        route(POST, ofTemplate + ":build", writes, template::build),
        route(POST, ofTemplate + ":edit", writes, template::edit),
        route(POST, ofTemplate + ":save", writes, template::save),
        route(POST, ofTemplate + ":discard", writes, template::discard),
        route(POST, ofTemplate + ":take-over", writes, template::takeOver),
        route(POST, ofTemplate + "/terminal:ticket", Gate.TERMINAL, template::terminalTicket),
        route(POST, THREAD + "/participants", writes, endpoints::addParticipant),
        route(DELETE, THREAD + "/participants/{id}", writes, endpoints::removeParticipant),
        route(POST, THREAD + "/agents", writes, endpoints::addAgent),
        route(DELETE, THREAD + "/agents/{id}", writes, endpoints::removeAgent),
        route(POST, THREAD + "/queue/{agent}:run-now", writes, queue::runNow),
        route(DELETE, THREAD + "/queue/{agent}", writes, queue::removeQueued),
        route(PUT, THREAD + "/direct", writes, endpoints::setDirect),
        route(PUT, THREAD + "/scope", writes, queue::setCrossChannelScope),
        route(PUT, THREAD + "/cloak", writes, endpoints::setCloak),
        route(GET, THREAD + "/children", membership, endpoints::children),
        route(PUT, THREAD + "/task", writes, task::put),
        route(DELETE, THREAD + "/task", writes, task::remove),
        route(POST, THREAD + "/task:claim", writes, task::claim),
        route(POST, THREAD + "/task:renew", writes, task::renew),
        route(POST, THREAD + "/task:release", writes, task::release),
        route(POST, THREAD + ":read", membership, endpoints::readThread),
        route(POST, THREAD + ":done", writes, menu::doneThread),
        route(POST, THREAD + ":reopen", writes, menu::reopenThread),
        route(POST, THREAD + ":interrupt", writes, endpoints::interrupt),
        route(POST, THREAD + "/typing", writes, scale::typing),
        route(GET, THREAD, membership, endpoints::thread),
        route(PATCH, THREAD, writes, menu::updateThread),
        route(GET, THREAD + "/messages", membership, endpoints::messages),
        route(POST, THREAD + "/messages", writes, endpoints::postMessage),
        route(POST, THREAD + "/messages/{message}:answer", writes, endpoints::answerAsk),
        route(GET, THREAD + "/steps/{message}", membership, endpoints::steps),
        route(GET, THREAD + "/computer", membership, computer::computer),
        route(PATCH, THREAD + "/computer", writes, computer::updateComputer),
        route(POST, THREAD + "/computer:start", writes, computer::startComputer),
        route(POST, THREAD + "/computer:stop", writes, computer::stopComputer),
        route(GET, THREAD + "/computer/holdings", writes, computer::holdings),
        route(POST, THREAD + "/computer:delete", writes, computer::deleteComputer),
        route(GET, THREAD + "/terminal/sessions", membership, computer::terminalSessions),
        route(
            PATCH,
            THREAD + "/terminal/sessions/{session}",
            writes,
            computer::renameTerminalSession),
        route(POST, THREAD + "/terminal:ticket", Gate.TERMINAL, computer::terminalTicket),
        route(POST, THREAD + "/files:ticket", Gate.TERMINAL, computer::filesTicket),
        route(GET, INBOX, membership, inbox::page),
        route(POST, INBOX + "/{item}:snooze", writes, inbox::snooze),
        route(POST, INBOX + "/{item}:done", writes, inbox::done),
        route(POST, INBOX + "/{item}:reopen", writes, inbox::reopen));
  }

  private static MessagingEndpoints.Endpoint afterMemberChange(
      MessagingEndpoints.Endpoint delegate, Environments environments) {
    return (personId, exchange, params) -> {
      var answer = delegate.run(personId, exchange, params);
      environments.membersChanged();
      return answer;
    };
  }

  private static Route<MessagingEndpoints.Endpoint> route(
      String method, String pattern, Gate gate, MessagingEndpoints.Endpoint handler) {
    return new Route<>(method, pattern, gate, handler);
  }
}
