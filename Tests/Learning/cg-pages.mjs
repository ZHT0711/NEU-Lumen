// Local integration test. NODE_PATH may point at a system Playwright installation.
// Uses an isolated headless DOM, synthetic responses and zero campus traffic.
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { readFileSync } from "node:fs";
const { chromium } = createRequire(import.meta.url)("playwright");
const source = readFileSync(new URL("../../NEU-Lumen/Core/Models/CGAssignments.swift", import.meta.url), "utf8");
const script = source.split('static let browserScript = #"""')[1].split('"""#')[0];
const browser = await chromium.launch({ headless: true });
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
    const { result, requests } = await page.evaluate(async ({ root, original, script, data }) => {
      const NativeAsync = Object.getPrototypeOf(async function () {}).constructor;
      const read = new NativeAsync("rootURL", "originalRootURL", "fetch", script);
      const requests = [];
      let reading = false;
      const result = await read(root, original, async (url, options) => {
        if (reading || options.credentials !== "include") throw Error("unexpected concurrent or anonymous read");
        reading = true;
        await Promise.resolve();
        requests.push(String(url));
        const html = data[String(url).slice(root.length)];
        reading = false;
        return {
          ok: Boolean(html), status: html ? 200 : 503, url: String(url), headers: new Headers(),
          arrayBuffer: async () => new TextEncoder().encode(html).buffer
        };
      });
      return { result, requests };
    }, { root, original, script, data });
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
    assert.deepEqual(requests, ["", "index.jsp?assignID=A&page=2", "index.jsp?assignId=B", "index.jsp?assignID=C"].map(path => root + path));
    await page.close();
  }
  console.log("CG direct + proxy DOM: pagination, duplicate aliases, mixed controls, partial results and read-only routes passed");
} finally {
  await browser.close();
}
