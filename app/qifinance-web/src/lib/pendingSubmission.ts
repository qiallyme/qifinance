export interface PendingSubmission { digest:string; id:string }
export function pendingSubmission(existing:PendingSubmission|null,digest:string,id:string):PendingSubmission {
  if(existing){
    if(existing.digest!==digest)throw new Error('A previous submission is unresolved. Retry its original values first.');
    return existing;
  }
  return {digest,id};
}
