// ChaosDesk's traffic in the busiest hour (docs/traffic-model.md), for k6 (api#89). Run it with
// run.sh, which supplies the settings below; load_test/k6/README.md explains it.
//
// Four scenarios, each starting new work at a set rate whether or not the app keeps up (k6's
// arrival-rate executors, the "open model"). Work k6 couldn't start because every virtual user was
// still busy is counted as dropped_iterations: the sign the app has fallen behind.
//
//   agent_work     2.8/s  list (its first page), open a ticket, list, open another, reply to it: 7 requests
//   status_changes 1.4/s  PATCH /tickets/:id, a status or an assignee
//   new_tickets    1.4/s  an email to support+<handle>@, through the relay endpoint
//   email_replies  1.4/s  an email to reply+<token>@, through the relay endpoint
//
// 2.8 × 7 + 1.4 × 3 = 23.8, the traffic model's "about 24" requests a second.
//
// Settings (environment variables):
//   PROFILE         smoke (10% of the rate for 1 minute) or ramp (0 to RATE over RAMP minutes, then
//                   held for HOLD minutes)
//   RATE            1.0 is the busiest hour; 0.5 is the window's average. Default 1.0
//   RAMP, HOLD      minutes, for ramp. Defaults 5 and 10
//   RELAY_PASSWORD  the relay endpoint's password (required)
//   BASE_URL, ORIGIN, INBOUND_DOMAIN, AGENTS_FILE: the bench's, by default
import http from "k6/http";
import { check } from "k6";
import { SharedArray } from "k6/data";
import encoding from "k6/encoding";
import exec from "k6/execution";

const BASE_URL = __ENV.BASE_URL || "https://chaosdesk-bench.orb.local";
// Writes need an Origin on the app's list (OriginCheck), as a browser's would carry.
const ORIGIN = __ENV.ORIGIN || "https://chaosdesk-bench-app.invalid";
const INBOUND_DOMAIN = __ENV.INBOUND_DOMAIN || "chaosdesk-bench-in.invalid";
const AGENTS_FILE = __ENV.AGENTS_FILE || "/data/agents.json";
const RELAY_PATH = "/rails/action_mailbox/relay/inbound_emails";

const PROFILE = __ENV.PROFILE || "smoke";
const RATE = Number(__ENV.RATE || "1.0");
const RAMP = Number(__ENV.RAMP || "5");
const HOLD = Number(__ENV.HOLD || "10");
if (!__ENV.RELAY_PASSWORD) throw new Error("RELAY_PASSWORD must be set");
if (!["smoke", "ramp"].includes(PROFILE)) throw new Error(`PROFILE must be smoke or ramp, not ${PROFILE}`);
if (!(RATE > 0) || !(RAMP > 0) || !(HOLD > 0)) throw new Error("RATE, RAMP and HOLD must be numbers above 0");
const RELAY_AUTH = `Basic ${encoding.b64encode(`actionmailbox:${__ENV.RELAY_PASSWORD}`)}`;

// Each company's handle, share, people (id and signed-in cookie), newest tickets and their reply
// tokens, from bin/rails load_test:agents. One copy shared by every virtual user.
const companies = new SharedArray("companies", () => JSON.parse(open(AGENTS_FILE)).companies);
if (companies.length === 0) throw new Error(`${AGENTS_FILE} has no companies`);
// Running totals of the shares, so a company is picked in proportion to its share of the traffic.
const cumulative = [];
let total = 0;
for (let i = 0; i < companies.length; i++) {
  total += companies[i].share;
  cumulative.push(total);
}

// Busiest-hour rates per second at RATE 1.0, from the traffic model.
const PER_SECOND = { agent_work: 2.8, status_changes: 1.4, new_tickets: 1.4, email_replies: 1.4 };

// Rates are whole numbers of iterations per timeUnit, so per minute keeps them close: 2.8/s is
// 168 a minute.
function scenario(name) {
  const perMinute = PER_SECOND[name] * 60 * RATE;
  const common = { exec: name, timeUnit: "1m", preAllocatedVUs: 10, maxVUs: 200 };
  if (PROFILE === "smoke") {
    return { ...common, executor: "constant-arrival-rate", rate: Math.max(1, Math.round(perMinute * 0.1)), duration: "1m" };
  }
  const target = Math.max(1, Math.round(perMinute));
  return {
    ...common,
    executor: "ramping-arrival-rate",
    startRate: 0,
    stages: [
      { target, duration: `${RAMP}m` },
      { target, duration: `${HOLD}m` },
    ],
  };
}

// Every request is named, and each name is held to the speed number: 95% under 500 ms
// (Week 3 plan). A miss fails the run.
const NAMES = [
  "GET /tickets",
  "GET /tickets/:id",
  "GET /users",
  "POST /tickets/:id/messages",
  "PATCH /tickets/:id",
  "POST relay (new ticket)",
  "POST relay (reply)",
];

export const options = {
  scenarios: Object.fromEntries(Object.keys(PER_SECOND).map((name) => [name, scenario(name)])),
  thresholds: Object.fromEntries(NAMES.map((name) => [`http_req_duration{name:${name}}`, ["p(95)<500"]])),
  summaryTrendStats: ["avg", "med", "p(90)", "p(95)", "p(99)", "max"],
};

function pick(list) {
  return list[Math.floor(Math.random() * list.length)];
}

function pickCompany() {
  const roll = Math.random() * total;
  let low = 0;
  let high = cumulative.length - 1;
  while (low < high) {
    const middle = (low + high) >> 1;
    if (cumulative[middle] < roll) low = middle + 1;
    else high = middle;
  }
  return companies[low];
}

// Sent as a browser sends it: the Cookie header, already escaped as Rails set it.
function agentParams(person, name, write) {
  const headers = { Cookie: person.cookie };
  if (write) {
    headers.Origin = ORIGIN;
    headers["Content-Type"] = "application/json";
  }
  return { headers, tags: { name } };
}

function expectStatus(response, status) {
  check(response, { [`${response.request.method} answered ${status}`]: (r) => r.status === status });
}

const WORDS = (
  "thanks for getting back to me the order still has not arrived and the tracking page says it " +
  "left the warehouse last week could you check what happened and let me know when it will be " +
  "delivered I also need a copy of the invoice for our accounts team please send it to this address"
).split(" ");

// About 500 bytes of new text (traffic model A9).
function body() {
  const words = [];
  let length = 0;
  while (length < 500) {
    const word = pick(WORDS);
    words.push(word);
    length += word.length + 1;
  }
  return `${words.join(" ")}.`;
}

// Unique within a run, so the relay never sees a Message-ID twice (it stores each email once).
function messageId() {
  return `<k6-${exec.scenario.name}-${exec.vu.idInTest}-${exec.vu.iterationInScenario}-${Date.now()}@load-test.example.test>`;
}

function email(to, subject, text) {
  const customer = `customer-${1 + Math.floor(Math.random() * 10000)}@mail.example.test`;
  return [
    `From: ${customer}`,
    `To: ${to}`,
    // The routed address: the Email Worker writes the envelope recipient here (InboundAddress).
    `X-Original-To: ${to}`,
    `Subject: ${subject}`,
    `Message-ID: ${messageId()}`,
    `Date: ${new Date().toUTCString()}`,
    "MIME-Version: 1.0",
    "Content-Type: text/plain; charset=UTF-8",
    "",
    text,
  ].join("\r\n");
}

function relay(source, name) {
  const response = http.post(`${BASE_URL}${RELAY_PATH}`, source, {
    headers: { "Content-Type": "message/rfc822", Authorization: RELAY_AUTH },
    tags: { name },
  });
  expectStatus(response, 204);
}

function openTicket(person, id) {
  const responses = http.batch([
    ["GET", `${BASE_URL}/tickets/${id}`, null, agentParams(person, "GET /tickets/:id")],
    ["GET", `${BASE_URL}/users`, null, agentParams(person, "GET /users")],
  ]);
  responses.forEach((response) => expectStatus(response, 200));
}

// The first page, as the paged Vue app asks for it (api#97, frontend#48). Agents mostly look at the
// newest tickets (traffic model, A11); an older page should cost the same, since each page reads its
// rows straight off an index (api#97's re-measure checks it).
const PAGE_SIZE = 50;

function listTickets(person) {
  expectStatus(http.get(`${BASE_URL}/tickets?limit=${PAGE_SIZE}`, agentParams(person, "GET /tickets")), 200);
}

// Traffic model A6: 2 list loads and 2 ticket opens for each reply.
export function agent_work() {
  const company = pickCompany();
  const person = pick(company.people);
  listTickets(person);
  openTicket(person, pick(company.tickets));
  listTickets(person);
  const id = pick(company.tickets);
  openTicket(person, id);
  const reply = http.post(`${BASE_URL}/tickets/${id}/messages`, JSON.stringify({ body: body() }),
    agentParams(person, "POST /tickets/:id/messages", true));
  expectStatus(reply, 201);
}

// Traffic model A7: mostly a status change, sometimes a new assignee.
export function status_changes() {
  const company = pickCompany();
  const person = pick(company.people);
  const change = Math.random() < 0.75
    ? { status: pick(["pending", "closed"]) }
    : { assignee_id: pick(company.people).id };
  const response = http.patch(`${BASE_URL}/tickets/${pick(company.tickets)}`, JSON.stringify(change),
    agentParams(person, "PATCH /tickets/:id", true));
  expectStatus(response, 200);
}

export function new_tickets() {
  const company = pickCompany();
  relay(email(`support+${company.handle}@${INBOUND_DOMAIN}`, "Where is my order?", body()), "POST relay (new ticket)");
}

// A customer's answer, quoting the agent's last message as an email client would (A9).
export function email_replies() {
  const company = pickCompany();
  const text = `${body()}\r\n\r\nOn an earlier day, support wrote:\r\n> ${body()}`;
  relay(email(`reply+${pick(company.reply_tokens)}@${INBOUND_DOMAIN}`, "Re: Where is my order?", text), "POST relay (reply)");
}
