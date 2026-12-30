export function apiBaseUrl(production: boolean, configured?: string): string {
  return production ? 'https://api.askcody.me' : configured || 'http://localhost:8787';
}

export function authRedirectUrl(production: boolean, location: { hostname: string; origin: string }, configured?: string): string {
  if (production) return 'https://finance.askcody.me/';
  const value = configured?.trim();
  if (value) return value.endsWith('/') ? value : `${value}/`;
  if (location.hostname === 'localhost' || location.hostname === '127.0.0.1') {
    return `${location.origin}/`;
  }
  return 'https://finance.askcody.me/';
}
