import test from 'node:test';
import assert from 'node:assert/strict';
import { pendingSubmission } from './pendingSubmission.ts';
test('create and reuse the same identifier for an unresolved submission',()=>{
 const value=pendingSubmission(null,'digest-a','id1');
 assert.deepEqual(value,{digest:'digest-a',id:'id1'});
 assert.equal(pendingSubmission(value,'digest-a','id2').id,'id1');
});
test('do not create a new id when the previous submission is unresolved',()=>{
 assert.throws(()=>pendingSubmission({digest:'digest-a',id:'id1'},'digest-b','id2'),/unresolved/);
});
