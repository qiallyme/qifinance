import test from 'node:test';
import assert from 'node:assert/strict';
import {workspaceMode} from './workspaceMode.ts';
const base={isLoading:false,lastUpdatedAt:null,syncError:null,recoveryState:null};
test('no ordinary dashboard before the first verified API response',()=>{
 assert.equal(workspaceMode({...base,isLoading:true}),'loading');
 assert.equal(workspaceMode({...base,syncError:'API unavailable'}),'blocked');
 assert.equal(workspaceMode(base),'blocked');
});
test('canonical review does not show a normal dashboard with false zero balances',()=>{
 assert.equal(workspaceMode({...base,lastUpdatedAt:'now',recoveryState:{readOnly:true}}),'recovery');
});
test('the existing dashboard remains available after a verified ordinary response',()=>{
 assert.equal(workspaceMode({...base,lastUpdatedAt:'now'}),'ready');
});
