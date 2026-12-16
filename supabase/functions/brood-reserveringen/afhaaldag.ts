// Van de webshopkeuze ("Zaterdag 19 december") naar een datum. In de tekst staat geen jaar:
// het is de eerste keer dat die dag voorkomt op of na de besteldatum.
const MND = ["januari", "februari", "maart", "april", "mei", "juni", "juli", "augustus", "september", "oktober", "november", "december"];

export function afhaaldatum(keuze: string, besteld: string): string | null {
  const m = keuze.toLowerCase().match(/(\d{1,2}) (januari|februari|maart|april|mei|juni|juli|augustus|september|oktober|november|december)/);
  if (!m) return null;
  const dag = Number(m[1]), maand = MND.indexOf(m[2]);
  const vanaf = Date.parse(besteld.slice(0, 10) + "T00:00:00Z");
  const jaar = new Date(vanaf).getUTCFullYear();
  let t = Date.UTC(jaar, maand, dag);
  if (t < vanaf) t = Date.UTC(jaar + 1, maand, dag);
  return new Date(t).toISOString().slice(0, 10);
}
