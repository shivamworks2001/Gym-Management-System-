import {test} from 'node:test';
import assert from 'node:assert/strict';
import {JSDOM} from 'jsdom';
import {corePage} from '../worker/core-page.js';
const tick=()=>new Promise(resolve=>setImmediate(resolve));
test('workspace handles empty dashboard, member form, errors and plan form',async()=>{
 const saves=[];const dom=new JSDOM(corePage,{url:'https://test/gym',runScripts:'dangerously',beforeParse(w){w.AbortSignal=AbortSignal;w.fetch=async(url,options={})=>{const r=new URL(url,'https://test').searchParams.get('resource');if(options.method==='POST'){const data=JSON.parse(options.body);saves.push(data);return {ok:true,json:async()=>({id:'saved-member'})};}const data=r==='context'?{user:{name:'Owner',role:'Super Admin'},branches:[{id:'branch1',name:'Main Branch'}],settings:{currency:'INR'}}:r==='dashboard'?{stats:{},previous_revenue:0,growth:[],revenue:[],attendance:[],distribution:[],recent_members:[],expirations:[],payments:[],activities:[]}:{rows:[],total:0};return {ok:true,json:async()=>data};};}});
 const w=dom.window,d=w.document;w.HTMLDialogElement.prototype.showModal=function(){this.open=true;};w.HTMLDialogElement.prototype.close=function(){this.remove();};
 await tick();await tick();assert.match(d.querySelector('#title').textContent,/Dashboard/);
 d.querySelector('[data-nav=members]').click();await tick();d.querySelector('#add-member').click();
 const form=d.querySelector('dialog form');form.elements.first_name.value='Alice';form.elements.mobile.value='123456789';
 form.querySelector('button[type=submit]').click();await tick();await tick();assert.equal(saves[0].operation,'member_save');assert.equal(saves[0].payload.details.gender,'');
 d.querySelector('[data-nav=subscriptions]').click();await tick();d.querySelector('[data-section=plans]').click();await tick();d.querySelector('#add-plan').click();assert.ok(d.querySelector('form [name=max_freeze_days]'));
 w.close();
});
