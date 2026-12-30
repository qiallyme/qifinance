export type WorkspaceMode = 'loading'|'blocked'|'recovery'|'ready';
export function workspaceMode(input: {isLoading:boolean;lastUpdatedAt:string|null;syncError:string|null;recoveryState:unknown}):WorkspaceMode {
  if(input.recoveryState)return 'recovery';
  if(input.isLoading&&!input.lastUpdatedAt)return 'loading';
  if(!input.lastUpdatedAt)return 'blocked';
  return 'ready';
}
