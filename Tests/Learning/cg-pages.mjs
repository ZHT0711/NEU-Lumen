// Local integration test. NODE_PATH may point at a system Playwright installation.
// Uses an isolated headless DOM, synthetic responses and zero campus traffic.
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { readFileSync } from "node:fs";
const { chromium, webkit } = createRequire(import.meta.url)("playwright");
const source = readFileSync(new URL("../../NEU-Lumen/Core/Models/CGAssignments.swift", import.meta.url), "utf8");
const script = source.split('static let browserScript = #"""')[1].split('"""#')[0];
const engine = process.argv.includes("--webkit") ? webkit : chromium;
const browser = await engine.launch({ headless: true });
try {
  for (const prefix of ["", "/http/proxy"]) {
    const page = await browser.newPage();
    const original = "http://neucsecg.neu.edu.cn/assignment/";
    const root = prefix ? "https://vpn.example" + prefix + "/assignment/" : original;
    const sidebar = '<div class="col-2"><a class="active" href="/assignment/index.jsp?assignID=A">实验一</a>' +
      '<button data-url="index.jsp?assignId=B">实验二</button><span class="text-muted">历史作业</span>' +
      '<a href="index.jsp?assignID=C">实验三</a></div>';
    const data = {
      "": sidebar + '<p>共 3 道题</p><table><tr><td><a href="programList_ce.jsp?proNum=1&amp;assignID=A">1. 循环</a>' +
        '<button onclick="return openAILeftFrame(\'题目\', &quot;/assignment/problemContent.jsp?problemId=abc&quot;, true)">查看</button></td>' +
        '<td>得分：100 完全正确</td><td>操作</td></tr></table>' +
        '<a href="index.jsp?assignID=A&amp;page=2">下一页</a>' +
        '<a href="index.jsp?assignID=A&amp;page=3&amp;action=submit">提交</a>' +
        '<a href="https://other.example/assignment/index.jsp?assignID=E">外站</a>',
      "index.jsp?assignID=A&page=2": '<p>共 3 题</p><table><tr><td><button onclick="return openAILeftFrame(\'AI\', &quot;/assignment/problemContent.jsp?problemId=xyz&quot;, true)">2、数组</button></td>' +
        '<td>答案错误</td></tr><tr><td><a data-href="programList.jsp?pronum=3">字符</a></td><td>还未提交</td></tr></table>' +
        '<a href="?assignID=A&page=2">重复分页</a><a href="javascript:evil()">坏链接</a>' +
        '<a href="https://other.example/assignment/problemContent.jsp?problemID=other">外站</a>',
      "index.jsp?assignId=B": '<p>作业时间：2026-11-01 08:00 至 2026-11-10 23:59</p>共 2 题' +
        '<a href="javascript:openAILeftFrame(\'题目内容\', \'/assignment/problemContent.jsp?problemID=opaque-1\')">取模</a>',
      "index.jsp?assignID=C": '<input type="password">'
    };
    const run = data => page.evaluate(async ({ root, original, script, data }) => {
      const NativeAsync = Object.getPrototypeOf(async function () {}).constructor;
      const read = new NativeAsync("rootURL", "originalRootURL", "fetch", script);
      const requests = [], events = [];
      const result = await read(root, original, async (url, options) => {
        const path = String(url).slice(root.length);
        requests.push(String(url));
        events.push("start " + path);
        if (options.credentials !== "include" || (options.method || "GET") !== "GET") throw Error("unexpected read");
        const html = data[path];
        if (!html) events.push("503 " + path);
        return {
          ok: Boolean(html), status: html ? 200 : 503, url: String(url), headers: new Headers(),
          arrayBuffer: async () => {
            await Promise.resolve();
            events.push("end " + path);
            return new TextEncoder().encode(html).buffer;
          }
        };
      });
      return { result, requests, events };
    }, { root, original, script, data });
    function checkOrder(read, order, failures = []) {
      assert.deepEqual(read.requests, order.map(path => root + path));
      assert.deepEqual(read.events, order.flatMap(path => ["start " + path, (failures.includes(path) ? "503 " : "end ") + path]));
    }
    const initial = await run(data);
    const { result } = initial;
    assert.equal(result.error, undefined);
    const [a, b, c] = result.assignments;
    assert.deepEqual(a.problems.map(x => x.title), ["循环", "数组", "字符"]);
    assert.match(a.problems[0].statusText, /完全正确/);
    assert.ok(a.problems.every(p => p.url.startsWith(root)));
    assert.equal(a.loaded, true);
    assert.equal(b.problems.length, 1);
    assert.equal(b.deadline, "2026-11-10 23:59");
    assert.equal(b.expectedCount, 2);
    assert.equal(b.loaded, false);
    assert.equal(c.history, true);
    assert.equal(c.loaded, false);
    assert.equal(result.warnings.length, 2);
    checkOrder(initial, ["", "index.jsp?assignID=A&page=2", "index.jsp?assignId=B", "index.jsp?assignID=C"]);

    const partial = await run({
      "": '<div class="col-2"><a class="active" href="index.jsp?assignID=A">实验一</a>' +
        '<a href="index.jsp?assignID=B&amp;page=1">实验二</a><a href="index.jsp?assignID=C">实验三</a>' +
        '<a href="index.jsp?assignID=D">实验四</a><a href="index.jsp?assignID=E">实验五</a></div>' +
        '<a href="programList.jsp?proNum=1">循环</a><a href="?page=2">2</a><a href="?page=3">3</a>',
      "?page=2": '<h3>服务暂不可用</h3>',
      "?page=3": '<a href="programList.jsp?proNum=3">数组</a><a href="?page=2">2</a>',
      "index.jsp?assignID=B&page=1": '<p>共2题</p><table><tr>' +
        '<td><a href="programList.jsp?proNum=1">1. 排序</a><span class="status">完全正确</span></td>' +
        '<td><a data-url="problemContent.jsp?problemID=q2">2. 查找</a><span class="status">未提交</span></td>' +
        '</tr></table>',
      "index.jsp?assignID=C": '<table><tr><td><a href="programList.jsp?proNum=1">计算</a></td>' +
        '<td>答案错误 <button data-url="problemContent.jsp?problemID=calc">详情</button></td></tr></table>' +
        '<a href="index.jsp?page=2">下一页</a>',
      "index.jsp?page=2": '<a class="active" href="index.jsp?assignID=A">实验一</a>' +
        '<a href="problemContent.jsp?problemID=foreign">其他作业的题目</a>',
      "index.jsp?assignID=D": '<a href="programList.jsp?proNum=1">矩阵</a><a href="?page=4">下一页</a>',
      "index.jsp?assignID=E": '<p>共 0 道题</p>'
    });
    assert.deepEqual(partial.result.assignments.map(item => [item.id, item.loaded, item.problems.map(p => p.title)]), [
      ["A", false, ["循环", "数组"]], ["B", true, ["排序", "查找"]], ["C", false, ["计算"]],
      ["D", false, ["矩阵"]], ["E", true, []]
    ]);
    const [, mixed, panel] = partial.result.assignments;
    assert.deepEqual(mixed.problems.map(p => p.statusText), ["完全正确", "未提交"]);
    assert.equal(panel.problems[0].statusText, "答案错误");
    assert.equal(partial.result.warnings.length, 3);
    assert.match(partial.result.warnings[2], /HTTP 503/);
    const order = ["", "?page=2", "?page=3", "index.jsp?assignID=B&page=1", "index.jsp?assignID=C",
      "index.jsp?page=2", "index.jsp?assignID=D", "index.jsp?page=4", "index.jsp?assignID=E"];
    checkOrder(partial, order, ["index.jsp?page=4"]);

    // The explicit cross-reference may arrive after both identifiers have already appeared.
    const overlap = await run({
      "": '<a class="active" href="index.jsp?assignID=A">实验一</a><p>共2题</p>' +
        '<a href="programList.jsp?proNum=1">排序</a><a href="problemContent.jsp?problemID=x">查看</a>' +
        '<div class="col-2"><a href="index.jsp?assignID=A&amp;page=2">下一页</a></div>',
      "index.jsp?assignID=A&page=2": '<a href="programList.jsp?proNum=1&amp;problemID=x">排序</a>' +
        '<a href="problemContent.jsp?problemID=y">循环</a>'
    });
    assert.deepEqual(overlap.result.assignments[0].problems.map(p => p.title), ["排序", "循环"]);
    checkOrder(overlap, ["", "index.jsp?assignID=A&page=2"]);

    const active = '<a class="active" href="index.jsp?assignID=A">实验一</a>';
    const cards = await run({ '': active + '<p>共 3 题</p>' +
      '<div class="problem-item"><a href="programList.jsp?proNum=1">排序</a>' +
      '<span class="result">测试数据1 完全正确</span><span class="result">测试数据2 答案错误</span></div>' +
      '<div class="problem-item"><div class="status"><a href="programList.jsp?proNum=2">未提交数据处理</a>' +
      '<span class="result">完全正确</span></div></div>' +
      '<div class="list-group-item"><a href="problemContent.jsp?problemID=d">详情</a>' +
      '<a href="programList.jsp?proNum=3">完全正确的定义</a><span class="status">评测中</span></div>' });
    const [cardList] = cards.result.assignments;
    assert.equal(cardList.loaded, true);
    assert.deepEqual(cardList.problems.map(p => p.statusText), ['测试数据1 完全正确 测试数据2 答案错误', '完全正确', '评测中']);
    assert.equal(cardList.problems[2].title, '完全正确的定义');
    assert.equal(cardList.problems[2].detailID, 'd');
    assert.match(cardList.problems[2].url, /problemID=d/);
    assert.equal(a.problems[0].detailID, 'abc');
    const more = '<a href="?page=2">下一页</a>';
    const solved = '得分：100 完全正确';
    const question = (number, detail, state, label = '详情') =>
      '<table><tr><td><a href="programList.jsp?proNum=' + number + '">排序</a></td><td>' + state +
      ' <button data-url="problemContent.jsp?problemID=' + detail + '">' + label + '</button></td></tr></table>';
    // The menu can show a different assignment's count and deadline before the actual content.
    const historyMenu = '<div class="col-2">' + active + '<span class="text-muted">历史作业</span>' +
      '<a href="index.jsp?assignID=H">往期<span class="badge">共 1 题</span></a>' +
      '<small>截止时间：2028-04-01 01:00</small></div>';
    const details = '<p>共 <b>3</b> 道题</p><p>截止时间：2030-01-03 18:00</p>';
    const current = details + question(1, 'a', solved);
    const scoped = await run({ '': historyMenu + current, 'index.jsp?assignID=A': historyMenu + current,
      'index.jsp?assignID=H': historyMenu.replace('class="active"', '') + '<p>共 1 题</p>' + question(1, 'h', solved) });
    const [recent, past] = scoped.result.assignments;
    assert.deepEqual([recent.expectedCount, recent.problems.length, recent.loaded, recent.deadline], [3, 1, false, '2030-01-03 18:00']);
    assert.deepEqual([past.history, past.expectedCount, past.loaded, past.deadline], [true, 1, true, '']);
    checkOrder(scoped, ['', 'index.jsp?assignID=A', 'index.jsp?assignID=H']);
    const noBody = await run({ '': historyMenu, 'index.jsp?assignID=A': historyMenu });
    assert.ok(noBody.result.assignments.every(item => !item.loaded && item.expectedCount === undefined && !item.deadline));
    const published = await run({ '': active + details });
    const [withoutRows] = published.result.assignments;
    assert.deepEqual([withoutRows.loaded, withoutRows.expectedCount, withoutRows.deadline, withoutRows.problems],
      [false, 3, '2030-01-03 18:00', []]);
    assert.equal(published.result.warnings.length, 1);
    checkOrder(published, ['', 'index.jsp?assignID=A'], ['index.jsp?assignID=A']);
    const misleading = await run({ '': active + '<script>"共 1 题"</script><div hidden>截止时间：2028-04-01 01:00</div>' +
      '<div class="problem-item"><a href="programList.jsp?proNum=1">共 1 题</a><span class="result">完全正确</span></div>' + details,
      'index.jsp?assignID=A': details });
    const [fromBody] = misleading.result.assignments;
    assert.deepEqual([fromBody.loaded, fromBody.expectedCount, fromBody.deadline, fromBody.problems[0].title],
      [false, 3, '2030-01-03 18:00', '共 1 题']);
    const overflow = await run({ '': active + '共 999999999999999999999999 题' + question(1, 'a', solved) });
    assert.equal(overflow.result.assignments[0].loaded, false);
    assert.equal(overflow.result.assignments[0].expectedCount, undefined);

    // A page-local ordinal is weaker than two distinct detail IDs, even for identical titles.
    const sameName = await run({
      '': active + question(1, 'a', solved) + more,
      '?page=2': question(1, 'b', '未提交') + '<a href="?page=3">3</a>',
      '?page=3': question(1, 'b', '未提交') + question(2, 'c', solved, '查看详情')
    });
    checkOrder(sameName, ['', '?page=2', '?page=3']);
    const [same] = sameName.result.assignments;
    assert.equal(same.loaded, true);
    assert.deepEqual(same.problems.map(p => [p.title, p.statusText]), [['排序', solved], ['排序', '未提交'], ['排序', solved]]);
    assert.equal(new Set(same.problems.map(p => p.id)).size, 3);
    assert.deepEqual(same.problems.map(p => p.detailID), ['a', 'b', 'c']);
    assert.match(same.problems[0].url, /problemID=a/);
    assert.match(same.problems[1].url, /problemID=b/);

    const sideBySide = await run({ '': active + '<table><tr>' +
      '<td><a href="programList.jsp?proNum=1">1. 排序</a><span class="status">完全正确</span></td>' +
      '<td><a href="problemContent.jsp?problemID=b">2. 排序</a><span class="status">未提交</span></td></tr></table>' });
    assert.deepEqual(sideBySide.result.assignments[0].problems.map(p => p.statusText), ['完全正确', '未提交']);
    const paired = await run({ '': active + '共2题<table><tr>' +
      '<td><a href="programList.jsp?proNum=1">1. 排序</a>完全正确<a href="problemContent.jsp?problemID=a">详情</a></td>' +
      '<td><a href="programList.jsp?proNum=2">2. 排序</a>未提交<a href="problemContent.jsp?problemID=b">详情</a></td></tr></table>' });
    assert.equal(paired.result.assignments[0].loaded, true);
    assert.deepEqual(paired.result.assignments[0].problems.map(p => p.statusText), ['完全正确', '未提交']);
    const ungraded = await run({ '': active + '<table><tr>' +
      '<td><a href="programList.jsp?proNum=1">1. 排序</a>完全正确</td>' +
      '<td><a href="problemContent.jsp?problemID=b">2. 排序</a></td></tr></table>' });
    assert.deepEqual(ungraded.result.assignments[0].problems.map(p => p.statusText), ['完全正确', '']);
    for (const [first, second] of [[solved, '未提交'], ['未提交', solved]]) {
      const conflict = await run({ '': active + question(1, 'a', first) + more,
        '?page=2': question(1, 'a', second) + question(2, 'b', solved) });
      assert.equal(conflict.result.assignments[0].problems.length, 2);
      assert.match(conflict.result.assignments[0].problems[0].statusText, /未提交/);
    }
    const firstPage = active + question(1, 'a', solved);
    for (const input of [
      { '': firstPage + more, '?page=2': firstPage },
      { '': firstPage + more, '?page=2': '<a href="programList.jsp?proNum=1">查找</a>' + question(2, 'b', solved) },
      { '': firstPage + '<a href="problemContent.jsp?problemID=">查找</a>' },
      { '': firstPage + '共1题' + question(2, 'b', solved) }
    ]) {
      const { result } = await run(input);
      assert.equal(result.assignments[0].loaded, false);
      assert.equal(result.warnings.length, 1);
    }
    const back = await run({ '': firstPage + more, '?page=2': question(2, 'b', solved) + '<a href="?page=1">1</a>',
      '?page=1': firstPage + more });
    checkOrder(back, ['', '?page=2', '?page=1']);
    assert.equal(back.result.assignments[0].loaded, true);

    // On the landing page the pager can be the only indication of the selected assignment.
    const paged = await run({
      "": '<h4>实验一</h4><p>共2题</p><a href="problemContent.jsp?problemId=x">排序</a>' +
        '<a href="index.jsp?assignID=A&amp;page=2">下一页</a>',
      "index.jsp?assignID=A&page=2": '<a href="programList.jsp?proNum=2">数组</a>' +
        '<a href="index.jsp?page=2&amp;assignID=A">重复</a>'
    });
    checkOrder(paged, ["", "index.jsp?assignID=A&page=2"]);
    assert.deepEqual(paged.result.assignments[0].problems.map(p => p.title), ["排序", "数组"]);
    assert.equal(paged.result.assignments[0].loaded, true);

    const unrelated = await run({
      "": '<a href="index.jsp?assignID=A">实验一</a><a href="programList.jsp?proNum=1">本次作业</a>' +
        '<a href="index.jsp?assignID=B&amp;page=2">其他作业分页</a>'
    });
    checkOrder(unrelated, [""]);
    assert.deepEqual(unrelated.result.assignments.map(item => item.id), ["A"]);

    const many = { "": '<a class="active" href="index.jsp?assignID=A">实验一</a>' +
      '<a href="programList.jsp?proNum=1">题目1</a><a href="?page=2">下一页</a>' };
    const allowed = [""];
    for (let n = 2; n <= 101; n++) {
      allowed.push("?page=" + n);
      many["?page=" + n] = '<a href="programList.jsp?proNum=' + n + '">题目' + n + '</a>' +
        '<a href="?page=' + (n + 1) + '">下一页</a>';
    }
    const capped = await run(many);
    checkOrder(capped, allowed);
    assert.equal(capped.result.assignments[0].problems.length, 101);
    assert.equal(capped.result.assignments[0].loaded, false);
    assert.match(capped.result.warnings[0], /上限/);
    await page.close();
  }
  console.log(engine.name(), "CG direct + proxy DOM: serial pagination, mixed problems, aliases, partial results and read-only routes passed");
} finally {
  await browser.close();
}
