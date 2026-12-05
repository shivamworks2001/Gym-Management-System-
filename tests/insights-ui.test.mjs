import {test} from 'node:test';
import assert from 'node:assert/strict';
import {JSDOM} from 'jsdom';
import {corePage} from '../worker/core-page.js';
const tick=()=>new Promise(r=>setImmediate(r));
test('reports filters and settings persist and custom member fields render',async()=>{
 const calls=[];let configuration={profile:{name:'Test Gym'},custom_fields:[{key:'occupation',label:'Occupation',type:'text',active:true}]};
 const dom=new JSDOM(corePage,{url:'https://test/gym',runScripts:'dangerously',beforeParse(w){w.AbortSignal=AbortSignal;w.fetch=async(url,opts={})=>{const r=new URL(url,'https://test').searchParams.get('resource');calls.push({url,opts});let data;if(opts.method==='POST'){const body=JSON.parse(opts.body);configuration=body.payload.configuration;data={version:1,saved:true};}else if(r==='context')data={user:{name:'Owner',role:'Super Admin'},branches:[{id:'b1',name:'Main Branch'}],settings:{currency:'INR'}};else if(r==='preferences')data=configuration;else if(r==='configuration')data={configuration,version:0,users:[]};else if(r==='dashboard')data={stats:{},previous_revenue:0,growth:[],revenue:[],attendance:[],distribution:[],recent_members:[],expirations:[],payments:[],activities:[]};else if(url==='/api/gym/account')data={gym:{name:'Test Gym',status:'active'}};else data={available:true,rows:[],total:0,series:[]};return {ok:true,json:async()=>data};};}});
 const w=dom.window,d=w.document;w.HTMLDialogElement.prototype.showModal=function(){this.open=true;};w.HTMLDialogElement.prototype.close=function(){this.remove();};
 try{await tick();await tick();d.querySelector('[data-nav=reports]').click();await tick();assert.ok(d.querySelector('#report-filters'));d.querySelector('#report-filters [name=type]').value='revenue';d.querySelector('#report-filters button').click();await tick();assert.ok(calls.some(c=>c.url.includes('resource=revenue')));
 d.querySelector('[data-nav=settings]').click();await tick();assert.equal(d.querySelector('#settings-content [name=name]'),null);assert.match(d.querySelector('#settings-content').textContent,/Test Gym/);d.querySelector('[data-setting-tab=tax]').click();await tick();assert.equal(d.querySelector('[name=gst]').readOnly,true);d.querySelector('[name=percent]').value='18';d.querySelector('#settings-content button').click();await tick();await tick();assert.equal(configuration.tax.percent,18);
 d.querySelector('[data-nav=members]').click();await tick();d.querySelector('#add-member').click();assert.ok(d.querySelector('[name=custom_occupation]'));
 }finally{w.close();}
});
