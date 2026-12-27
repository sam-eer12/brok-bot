import { getStars } from "../../stars";

export async function GET() {
  const count = await getStars();
  return Response.json({ count }, {
    status: count === null ? 503 : 200,
    headers: { "Cache-Control": count === null ? "no-store" : "public, s-maxage=60" },
  });
}
