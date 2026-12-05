import { test } from 'node:test';
import assert from 'node:assert/strict';
import { JSDOM } from 'jsdom';
import portal from '../worker/index.js';

for (const failure of [false, true]) test(`Create gym click shows ${failure ? 'server error' : 'success'} and submits once`, async () => {
  const html = await (await portal.fetch(new Request('https://portal.test/admin'), {})).text();
  const requests = [];
  const dom = new JSDOM(html, { url: 'https://portal.test/', runScripts: 'dangerously', beforeParse(window) {
    window.AbortSignal = AbortSignal;
    window.fetch = async (url, options = {}) => {
      if (url.startsWith('/api/platform-plans')) return {ok:true,json:async()=>({items:[{name:'Starter',currency:'INR',price:100}],total:1})};
      if (url === '/api/bootstrap') return { ok: true, json: async () => ({ user: null }) };
      if (url === '/api/gyms' && options.method === 'POST') {
        requests.push(JSON.parse(options.body));
        return { ok: !failure, json: async () => failure ? { error: 'Database permission denied' } : { code: 'GYM-TEST', invitation: 'Invitation pending' } };
      }
      return { ok: true, json: async () => [] };
    };
  }});
  const { window } = dom;
  await new Promise(resolve => setImmediate(resolve));
  window.Add();
  await new Promise(resolve => setImmediate(resolve));
  const form = window.document.querySelector('#gf');
  for (const input of form.querySelectorAll('input')) input.value = input.type === 'date' ? (input.name.includes('end') ? '2027-11-28' : '2026-11-28') : input.name.includes('email') ? 'test@example.com' : 'Test';
  for (const input of form.querySelectorAll('[autocomplete=new-password]')) input.value='Test-password-123';
  const toggle=form.querySelector('[data-password]');toggle.click();
  assert.equal(form.querySelector('#super-password').type,'text');toggle.click();
  assert.equal(form.querySelector('#super-password').type,'password');
  const button = form.querySelector('button:not([type="button"])');
  button.click();
  button.click();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(requests.length, 1, 'click must submit exactly one request');
  assert.equal(requests[0].name, 'Test');
  assert.match(form.querySelector('#fe').textContent, failure ? /Database permission denied/ : /Gym created: GYM-TEST/);
  assert.equal(button.disabled, !failure);
  assert.ok(form.isConnected, 'clicking inside must leave the modal open');
  window.document.querySelector('.modal').click();
  assert.equal(form.isConnected, false, 'backdrop click still closes the modal');
  window.close();
});
