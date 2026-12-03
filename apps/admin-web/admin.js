"use strict";

const byId = (id) => document.getElementById(id);
const sessionKey = "luna-admin-session";
const labels = {pending: "待处理", reviewing: "审核中", revision: "待补充", completed: "已完成", paused: "已暂停", cancelled: "已取消", failed: "失败"};
const senders = {user: "用户留言", operator: "人工回复", mock: "Mock 模拟回复"};
let session = null;
try { session = JSON.parse(sessionStorage.getItem(sessionKey)); } catch { /* Reauthenticate. */ }
let refreshRequest;
let currentRead;

function setSession(value) {
  session = value;
  if (value) sessionStorage.setItem(sessionKey, JSON.stringify(value));
  else sessionStorage.removeItem(sessionKey);
  byId("login-panel").hidden = Boolean(value);
  byId("logout").hidden = !value;
  byId("board").hidden = !value;
}

async function api(path, {method = "GET", data, auth = true, retry = true} = {}) {
  const headers = {};
  if (auth && session) headers.Authorization = "Bearer " + session.access_token;
  if (data) headers["Content-Type"] = "application/json";
  const response = await fetch("/api" + path, {method, headers, body: data ? JSON.stringify(data) : undefined});
  if (response.status === 401 && session && auth && retry) {
    refreshRequest ||= api("/auth/refresh", {
      method: "POST", data: {refresh_token: session.refresh_token}, auth: false,
    }).then(setSession).catch((error) => { setSession(null); throw error; }).finally(() => { refreshRequest = null; });
    await refreshRequest;
    return api(path, {method, data, auth, retry: false});
  }
  if (response.status === 204) return null;
  const result = await response.json();
  if (!response.ok) throw new Error(typeof result.detail === "string" ? result.detail : "请检查输入内容");
  return result;
}

function node(tag, text, className) {
  const item = document.createElement(tag);
  if (text != null) item.textContent = text;
  if (className) item.className = className;
  return item;
}

function notice(message) {
  byId("notice").textContent = message;
}

function picture(container, url) {
  if (!url) return;
  const image = node("img");
  image.src = url;
  image.alt = "随消息提交的图片";
  image.loading = "lazy";
  container.append(image);
}

const date = (value) => value ? new Date(value).toLocaleString("zh-CN") : "";
const post = (path, data) => api(path, {method: "POST", data});
const key = () => crypto.randomUUID();
const requestKey = (form) => form.dataset.requestKey ||= key();

function itemButton(text, action) {
  const button = node("button", text, "secondary");
  button.type = "button";
  button.addEventListener("click", () => perform([button], action));
  return button;
}

function renderMessages(board) {
  const target = byId("messages");
  const pending = new Set(board.pending.map((message) => message.id));
  target.replaceChildren();
  const persona = board.persona;
  const profile = [persona.name, persona.description, persona.tone, persona.review_standard].filter(Boolean);
  byId("persona").textContent = profile.join(" · ");
  byId("pending").textContent = String(pending.size);
  if (!board.messages.length) target.append(node("p", "用户发来消息后会显示在这里。", "muted"));
  for (const message of board.messages) {
    const entry = node("article", null, "entry");
    const kind = {task: "任务卡", task_review: "审核结果"}[message.kind];
    entry.append(node("h3", kind || senders[message.sender] || "系统消息"),
      node("small", [pending.has(message.id) ? "待处理" : "", date(message.created_at)].filter(Boolean).join(" · ")),
      node("p", message.retracted ? "消息已撤回" : message.body || "图片消息"));
    picture(entry, message.image_url);
    if (pending.has(message.id) && board.mock_enabled) {
      entry.append(itemButton("生成模拟回复", async () => {
        await api("/admin/mock-replies/" + message.id, {method: "POST"});
        notice("已发送 Mock 模拟回复。");
        await load();
      }));
    }
    target.append(entry);
  }
}

function renderSubmissions(submissions) {
  const target = byId("submissions");
  target.replaceChildren();
  if (!submissions.length) target.append(node("p", "暂无任务证明。", "muted"));
  for (const item of submissions) {
    const box = node("article", null, "entry");
    box.append(node("h3", item.task_title), node("small", date(item.created_at)));
    if (item.body) box.append(node("p", item.body));
    picture(box, item.image_url);
    if (item.review) {
      box.append(node("p", (item.review.approved ? "已通过" : "待补充") + " · " + (item.review.note || "无备注")));
    } else if (item.can_review) {
      const form = node("form");
      const label = node("label", "审核意见");
      const note = node("input");
      note.maxLength = 2000;
      label.append(note);
      const actions = node("div", null, "row");
      const approve = node("button", "通过并计分");
      const revise = node("button", "要求补充", "secondary");
      approve.value = "approve";
      revise.value = "revise";
      actions.append(approve, revise);
      form.append(label, actions);
      form.addEventListener("submit", (event) => {
        event.preventDefault();
        perform([approve, revise], async () => {
          await post("/admin/submissions/" + item.id + "/review",
            {approved: event.submitter.value === "approve", note: note.value});
          notice("已保存审核结果。");
          await load();
        });
      });
      box.append(form);
    }
    target.append(box);
  }
}

function renderRows(id, items, empty, render) {
  const parent = byId(id);
  parent.replaceChildren();
  if (!items.length) parent.append(node("p", empty, "muted"));
  for (const item of items) {
    const row = node("article", null, "entry");
    render(row, item);
    parent.append(row);
  }
}

function load() {
  if (currentRead) return currentRead;
  currentRead = (async () => {
    const [board, submissions, tasks, events] = await Promise.all(
      ["/admin/board", "/admin/submissions", "/tasks", "/admin/events"].map((path) => api(path)));
    renderMessages(board);
    renderSubmissions(submissions);
    byId("points").textContent = String(board.points);
    renderRows("task-list", tasks, "暂无任务。", (row, task) => {
      row.append(node("h3", task.title), node("small", [labels[task.status] || task.status,
        task.category, task.deadline ? "截止 " + date(task.deadline) : ""].filter(Boolean).join(" · ")));
    });
    renderRows("event-list", events, "暂无事件。", (row, event) => {
      row.append(node("h3", event.event_type),
        node("small", [labels[event.status] || event.status, event.adapter === "mock" ? "Mock 投递" : "",
          date(event.created_at), event.error_message].filter(Boolean).join(" · ")));
      if (event.status === "failed") row.append(itemButton("重试事件", async () => {
        await api("/admin/events/" + event.id + "/retry", {method: "POST"});
        notice("事件已重新排队。");
        await load();
      }));
    });
  })().finally(() => { currentRead = null; });
  return currentRead;
}

async function perform(buttons, action) {
  if (buttons.some((button) => button.disabled)) return;
  buttons.forEach((button) => { button.disabled = true; });
  try { await action(); } catch (error) { notice(error.message || "操作未完成"); }
  finally { buttons.forEach((button) => { button.disabled = false; }); }
}

function bindForm(id, action) {
  const form = byId(id);
  form.addEventListener("submit", (event) => {
    event.preventDefault();
    perform([...form.querySelectorAll("button")], async () => {
      await action(Object.fromEntries(new FormData(form)), form);
      form.reset();
      delete form.dataset.requestKey;
      await load();
    });
  });
  form.addEventListener("input", () => { delete form.dataset.requestKey; });
}

bindForm("login", async (data) => {
  const tokens = await api("/auth/login", {method: "POST", data, auth: false});
  setSession(tokens);
  notice("已登录管理台。");
});
bindForm("reply", async (data, form) => {
  await post("/admin/replies", {...data, request_key: requestKey(form)});
  notice("人工回复已发送。");
});
bindForm("task", async (data) => {
  await post("/admin/tasks", {...data, points: Number(data.points),
    deadline: data.deadline ? new Date(data.deadline).toISOString() : null});
  notice("任务已发布。");
});
bindForm("adjust", async (data, form) => {
  await post("/admin/points", {...data, delta: Number(data.delta), request_key: requestKey(form)});
  notice("已记录积分调整。");
});
bindForm("request-event", async (data, form) => {
  await post("/admin/events", {...data, request_key: requestKey(form)});
  notice("事件已创建。");
});

byId("logout").addEventListener("click", () => perform([byId("logout")], async () => {
  try { await api("/auth/logout", {method: "POST"}); }
  finally { setSession(null); notice("已退出登录。"); }
}));
setSession(session);
if (session) load().catch((error) => notice(error.message));
setInterval(() => { if (session && !document.hidden) load().catch((error) => notice(error.message)); }, 5000);
