import React, { useState } from 'react';
import { qifinanceApi, type FinanceState } from '../lib/qifinanceApi';
import { pendingSubmission, type PendingSubmission } from '../lib/pendingSubmission';
const inputClass="block w-full bg-zinc-950 border border-zinc-700 rounded-lg px-3 py-2 text-sm";
const labelClass="block space-y-1 text-xs text-zinc-300";
const buttonClass="rounded-lg bg-emerald-400 text-zinc-950 font-semibold text-sm px-4 py-2 disabled:opacity-50";
const today = () => new Date().toISOString().slice(0,10);
const money = (value:number) => new Intl.NumberFormat('en-US',{style:'currency',currency:'USD'}).format(value);
async function submitWithStableId<T extends object>(scope:string,kind:string,payload:T,submit:(data:T&{id:string})=>Promise<unknown>) {
  const digest=Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(JSON.stringify(payload))))).map(b=>b.toString(16).padStart(2,'0')).join('');
  const key='qifi_pending_'+scope+'_'+kind;
  const stored=sessionStorage.getItem(key);
  const previous=stored?JSON.parse(stored) as PendingSubmission:null;
  const result=pendingSubmission(previous,digest,crypto.randomUUID());
  sessionStorage.setItem(key,JSON.stringify(result));
  await submit({...payload,id:result.id});
  // Acknowledgment already verified by API; clicking again after refresh failure
  // must not be interpreted as retry of an unresolved financial write.
  sessionStorage.removeItem(key);
}
export default function CanonicalTestPanel({state,refresh}:{state:FinanceState;refresh:()=>Promise<void>}) {
  const [cash,setCash]=useState({sourceAccountId:'',categoryAccountId:'',amount:'',date:today(),description:''});
  const [bill,setBill]=useState({title:'',amount:'',dueDate:today(),cadence:'once'});
  const [busy,setBusy]=useState(false),[notice,setNotice]=useState('');
  const eligible=state.financialAccounts.filter(a=>a.is_active&&['cash','checking','wallet','savings'].includes(a.account_kind));
  const categories=state.ledgerAccounts.filter(a=>a.is_active&&!a.is_contra&&a.type===(Number(cash.amount)<0?'expense':'revenue'));
  const post=async(kind:'cash'|'bill')=>{
    if(busy || (state.testRegister!==true && state.mvpRegister!==true) || state.readOnly!==false || !state.workspaceId)return;
    setBusy(true);setNotice('');
    try{
      if(kind==='cash'){
        await submitWithStableId(state.workspaceId,'cash',cash,values=>qifinanceApi.postCanonicalCash(values));
        setCash({...cash,amount:'',description:''});
      } else {
        await submitWithStableId(state.workspaceId,'bill',bill,values=>qifinanceApi.postCanonicalBill(values));
        setBill({...bill,title:'',amount:''});
      }
      setNotice(state.testRegister?'Confirmed in the synthetic ledger.':'Entry confirmed.');
      try{await refresh();}catch{setNotice('Entry confirmed; readback refresh failed. Retry connection rather than posting again.');}
    }catch(e){setNotice(e instanceof Error?e.message:'Entry unconfirmed. Retry the same values.');}
    finally{setBusy(false);}
  };
  if((state.testRegister!==true&&state.mvpRegister!==true)||state.readOnly!==false||!state.workspaceId)return null;
  return <section className="space-y-6 border-t border-zinc-800 pt-6">
    <div><h2 className="font-semibold text-lg">{state.testRegister?'Synthetic register test':'Cash register & bills'}</h2><p className="text-xs text-amber-200">{state.testRegister?'Synthetic environment only.':'Initial finance release: new cash entries and bill scheduling. Editing, reversals and full accounting features are not enabled.'} Account opening balances are unverified.</p></div>
    {notice&&<p role="status" className="text-sm text-zinc-200">{notice}</p>}
    <form className="space-y-3" onSubmit={e=>{e.preventDefault();void post('cash');}}>
      <h3 className="text-sm font-bold">Record money in or out</h3>
      <label className={labelClass}>Signed amount (negative expense, positive income)<input required inputMode="decimal" className={inputClass} value={cash.amount} onChange={e=>setCash({...cash,amount:e.target.value,categoryAccountId:''})}/></label>
      <label className={labelClass}>Cash account<select required className={inputClass} value={cash.sourceAccountId} onChange={e=>setCash({...cash,sourceAccountId:e.target.value})}><option value="">Choose cash account</option>{eligible.map(a=><option key={a.id} value={a.id}>{a.name}</option>)}</select></label>
      <label className={labelClass}>Category<select required className={inputClass} value={cash.categoryAccountId} onChange={e=>setCash({...cash,categoryAccountId:e.target.value})}><option value="">Choose ledger category</option>{categories.map(a=><option key={a.id} value={a.id}>{a.name}</option>)}</select></label>
      <label className={labelClass}>Date<input required type="date" className={inputClass} value={cash.date} onChange={e=>setCash({...cash,date:e.target.value})}/></label>
      <label className={labelClass}>Description<input required className={inputClass} value={cash.description} onChange={e=>setCash({...cash,description:e.target.value})}/></label>
      <button className={buttonClass} disabled={busy}>{state.testRegister?'Record test entry':'Record entry'}</button>
    </form>
    <ul className="space-y-1">{state.transactions.map(t=><li key={String(t.id)} className="flex justify-between gap-2 text-sm border-b border-zinc-800 py-2"><span>{String(t.transaction_date)} · {String(t.description)}</span><span>{money(Number(t.amount))}</span></li>)}</ul>
    <form className="space-y-3 border-t border-zinc-800 pt-4" onSubmit={e=>{e.preventDefault();void post('bill');}}>
      <h3 className="text-sm font-bold">Schedule a bill</h3>
      <label className={labelClass}>Title<input required className={inputClass} value={bill.title} onChange={e=>setBill({...bill,title:e.target.value})}/></label>
      <label className={labelClass}>Amount<input required inputMode="decimal" className={inputClass} value={bill.amount} onChange={e=>setBill({...bill,amount:e.target.value})}/></label>
      <label className={labelClass}>Due date<input required type="date" className={inputClass} value={bill.dueDate} onChange={e=>setBill({...bill,dueDate:e.target.value})}/></label>
      <label className={labelClass}>Frequency<select className={inputClass} value={bill.cadence} onChange={e=>setBill({...bill,cadence:e.target.value})}>{['once','weekly','biweekly','monthly','yearly'].map(c=><option key={c}>{c}</option>)}</select></label>
      <button className={buttonClass} disabled={busy}>{state.testRegister?'Schedule test bill':'Schedule bill'}</button>
    </form>
    <ul className="space-y-1">{state.billSchedule?.map(b=><li key={b.id} className="flex justify-between text-sm gap-2 border-b border-zinc-800 py-2"><span>{b.title} · {b.due_date} · {b.status}</span><span>{money(b.amount)}</span></li>)}</ul>
    <p className="text-xs text-zinc-400">Scheduled bills are not deducted until a payment is recorded.</p>
  </section>;
}
