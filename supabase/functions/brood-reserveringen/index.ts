// Broodreserveringen uit de webshop voor de kassa: lijst op afhaaldag en naam, en afvinken.
// Toegang: de sleutelbarcode van de kassa (zelfde als bij de cadeaubonnen), want hier staan klantnamen in.
// Het afvinken wordt alleen in Supabase bewaard; aan de bestelling in WooCommerce verandert niets.
import { createClient } from "npm:@supabase/supabase-js@2.45.4";
import { afhaaldatum } from "./afhaaldag.ts";

// WooCommerce-producten die je als brood kunt reserveren (30704 = Desembrood).
const BROOD = [30704];
const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (s: number, b: unknown) => new Response(JSON.stringify(b), { status: s, headers: { ...CORS, "Content-Type": "application/json" } });
type Rec = Record<string, any>;

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json(405, { fout: "Alleen POST" });
  const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
  const b = await req.json().catch(() => ({}));

  const { error: geenToegang } = await sb.rpc("cadeaubon_status", { p_code: "", p_sleutel: String(b.sleutel ?? "") });
  if (geenToegang) return json(geenToegang.message === "GEEN_TOEGANG" ? 401 : 500, { fout: geenToegang.message });

  if (b.actie === "afvinken") {
    const regel = Number(b.regel_id);
    if (!Number.isInteger(regel) || regel <= 0) return json(400, { fout: "Onbekende regel" });
    const { error } = b.opgehaald === true
      ? await sb.from("brood_afgehaald").upsert({ regel_id: regel, ordernummer: String(b.ordernummer ?? ""), kassa: String(b.kassa ?? "") })
      : await sb.from("brood_afgehaald").delete().eq("regel_id", regel);
    return error ? json(500, { fout: error.message }) : json(200, { ok: true });
  }

  try {
    const auth = "Basic " + btoa(`${Deno.env.get("WOO_CONSUMER_KEY")}:${Deno.env.get("WOO_CONSUMER_SECRET")}`);
    const vanaf = new Date(Date.now() - 120 * 864e5).toISOString().slice(0, 19);
    const grens = new Date(Date.now() - 14 * 864e5).toISOString().slice(0, 10);
    const regels: Rec[] = [];
    for (const product of BROOD) {
      for (let pagina = 1; ; pagina++) {
        const url = `https://graanenzo.nl/wp-json/wc/v3/orders?product=${product}&status=processing,completed,on-hold&after=${vanaf}&per_page=100&page=${pagina}`;
        const r = await fetch(url, { headers: { Authorization: auth, Accept: "application/json", "User-Agent": "GraanEnZo-Kassa/1.0" }, signal: AbortSignal.timeout(30000) });
        if (!r.ok) throw new Error(`WooCommerce gaf code ${r.status}`);
        for (const o of await r.json() as Rec[]) {
          for (const l of o.line_items || []) {
            if (l.product_id !== product) continue;
            const keuze = String((l.meta_data || []).find((m: Rec) => String(m.display_key ?? m.key).toLowerCase() === "ophalen")?.display_value ?? "");
            const datum = afhaaldatum(keuze, String(o.date_created));
            if (datum && datum < grens) continue;
            regels.push({
              regel_id: l.id,
              ordernummer: String(o.number || o.id),
              naam: [o.billing?.first_name, o.billing?.last_name].filter(Boolean).join(" "),
              telefoon: o.billing?.phone || "",
              product: l.parent_name || l.name,
              aantal: l.quantity,
              keuze,
              datum,
              betaald: o.status !== "on-hold",
              notitie: o.customer_note || "",
            });
          }
        }
        if (pagina >= Number(r.headers.get("X-WP-TotalPages") || 1)) break;
      }
    }
    const { data: af, error } = await sb.from("brood_afgehaald").select("regel_id, afgehaald_op").in("regel_id", regels.map((r) => r.regel_id));
    if (error) throw new Error(error.message);
    const op = new Map((af ?? []).map((a: Rec) => [Number(a.regel_id), a.afgehaald_op]));
    return json(200, { regels: regels.map((r) => ({ ...r, afgehaald_op: op.get(r.regel_id) ?? null })) });
  } catch (e) {
    return json(502, { fout: String((e as Error).message) });
  }
});
