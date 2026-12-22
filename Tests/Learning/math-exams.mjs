// Synthetic DOM only. Uses a local Playwright installation, e.g. NODE_PATH=$(npm root -g).
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { readFileSync } from "node:fs";
const { chromium, webkit } = createRequire(import.meta.url)("playwright");
const source = readFileSync(new URL("../../NEU-Lumen/Core/Models/MathExamPortal.swift", import.meta.url), "utf8");
const script = source.split('static let readVisible = #"""')[1].split('"""#')[0];
assert.doesNotMatch(script, /localStorage|sessionStorage|document\.cookie|\.value\b|fetch\(|\.click\(|XMLHttpRequest|\.submit\(/);
const engine = process.argv.includes("--webkit") ? webkit : chromium;
const browser = await engine.launch({headless: true});
try {
  const page = await browser.newPage();
  await page.route("**/*", route => route.fulfill({contentType:"text/html",body:"<!doctype html><body></body>"}));
  const path = "https://school.example/main/xkxt/chooseExam";
  await page.goto(path);
  async function read(html, mode, expectedPage = path) {
    await page.setContent(html);
    return await page.evaluate(({script, expectedPage, mode}) => new Function("expectedPage", "mode", script)(expectedPage,mode), {script,expectedPage,mode});
  }
  const selection = '<div class="mu-input"><label>科目/考试</label><div>数学分析/上机测验</div></div>' +
    '<div class="mu-alert">info 该考试可选开始日期为：2027-03-01    周一，结束日期为：2027-03-05    周五</div>' +
    '<div style="display:none" class="mu-alert">该考试可选开始日期为：2027-04-01，结束日期为：2027-04-05</div>' +
    '<input value="do-not-return"><div>额外的个人信息</div>';
  assert.deepEqual(await read(selection, "selection"), [{title:"数学分析/上机测验",first:"2027-03-01",last:"2027-03-05"}]);
  // The selector's alert remains on screen even when there are no papers.
  const placeholder = selection.replace("数学分析/上机测验", "暂无数据").replace("2027-03-05", "2027-03-01");
  assert.deepEqual(await read(placeholder, "selection"), []);
  assert.deepEqual(await read(selection.replace("数学分析/上机测验", ""), "selection"), []);
  assert.deepEqual(await read(selection.replace('class="mu-input"', 'class="mu-input" aria-disabled="true"'), "selection"), []);
  assert.deepEqual(await read(selection.replace("2027-03-05", "2027-03-050"), "selection"), []);
  assert.deepEqual(await read('<div style="opacity:0">' + selection + '</div>', "selection"), []);
  assert.deepEqual(await read(selection + '<input type="password">', "selection"), []);
  assert.deepEqual(await read(selection, "selection", path + "Changed"), []);
  assert.deepEqual(await read(selection, "booked"), []);
  const desktop = '<table><tr><th>课程名称</th><th>考试名称</th><th>考试地点</th><th>考试时间</th><th>状态&操作</th></tr>' +
    '<tr><td>线性代数</td><td>第一单元</td><td>合成机房 3</td><td>2027-03-02    09:30:00-10:40:00</td><td>撤销</td></tr>' +
    '<tr><td>高数</td><td>第二单元</td><td>机房</td><td>2025-01-01 10:00-11:00</td><td>已过期</td></tr></table>';
  assert.deepEqual(await read(desktop, "booked"), [{title:"线性代数 · 第一单元",place:"合成机房 3",day:"2027-03-02",start:"09:30:00",end:"10:40:00"}]);
  for (const action of ["取消预约", "不可撤销"]) {
    assert.deepEqual(await read(desktop.replace("撤销", action), "booked"), await read(desktop, "booked"));
  }
  assert.deepEqual(await read(desktop.replace("10:40:00", "10:40:000"), "booked"), []);
  assert.deepEqual(await read(desktop.replace("<td>合成机房 3", "<td hidden>合成机房 3"), "booked"), []);
  const mobile = '<div class="mu-list-item"><div class="mu-item-title">试卷甲</div><div class="mu-item-sub-title">课程:&nbsp;高数</div>' +
    '<div class="mu-item-sub-title">地点:&nbsp;图书馆 101</div><div class="mu-item-sub-title">时间:&nbsp;2027-03-03    14:00-16:00</div></div>';
  assert.deepEqual(await read(mobile + '<div hidden>' + mobile + '</div>', "booked"), [
    {title:"高数 · 试卷甲",place:"图书馆 101",day:"2027-03-03",start:"14:00",end:"16:00"}]);
  // On phones each field is its own nested list item. The exam heading is
  // outside the collapsible container that holds those fields.
  const nested = mobile.replace('</div><div class="mu-item-sub-title">', '</div><div class="mu-list-nested"><div class="mu-item-sub-title">') + '</div>';
  const second = nested.replace("试卷甲", "试卷乙").replace("高数", "概率论");
  assert.deepEqual(await read(nested + second, "booked"), [
    {title:"高数 · 试卷甲",place:"图书馆 101",day:"2027-03-03",start:"14:00",end:"16:00"},
    {title:"概率论 · 试卷乙",place:"图书馆 101",day:"2027-03-03",start:"14:00",end:"16:00"}]);
  for (const status of ["已过期", "已取消", "已撤销", "已失效", "已作废", "已结束", "状态：失效"]) {
    assert.deepEqual(await read(desktop.replace("撤销", status), "booked"), [], status);
    assert.deepEqual(await read(nested.replace("试卷甲", "试卷甲 " + status), "booked"), [], status);
  }
  assert.deepEqual(await read(nested.replace('class="mu-list-nested"', 'style="height:0;overflow:hidden"'), "booked"), []);
  const missingTime = nested.replace(/<div class="mu-item-sub-title">时间:[^<]+<\/div>/, "");
  const missingPlace = second.replace(/<div class="mu-item-sub-title">地点:[^<]+<\/div>/, "");
  assert.deepEqual(await read('<div>' + missingTime + missingPlace + '</div>', "booked"), []);
  assert.deepEqual(await read('<p>暂无数据!</p>', "booked"), []);
  console.log(engine.name(), "Math exam DOM: school selector, desktop and nested bookings, hidden/empty/expired pages, password and navigation guards passed");
} finally { await browser.close(); }
