// Static files on Cloudflare Workers answer a Range request with the whole
// file, which leaves a player unable to seek. This runs in front of the promo
// film only (`run_worker_first` in wrangler.jsonc) and answers with the part
// that was asked for.
export default {
  async fetch(request, env) {
    const headers = new Headers(request.headers);
    headers.delete('range');
    const whole = await env.ASSETS.fetch(new Request(request, { headers }));
    if (whole.status !== 200) return whole;

    const answer = new Headers(whole.headers);
    answer.set('accept-ranges', 'bytes');
    const condition = request.headers.get('if-range');
    const changed = condition && condition !== whole.headers.get('etag');
    const range = request.headers.get('range')?.match(/^bytes=(\d*)-(\d*)$/);
    if (request.method !== 'GET' || changed || !range || (!range[1] && !range[2])) {
      return new Response(whole.body, { headers: answer });
    }

    const film = await whole.arrayBuffer();
    const size = film.byteLength;
    const last = size - 1;
    const [start, end] = range[1]
      ? [Number(range[1]), range[2] ? Math.min(Number(range[2]), last) : last]
      : [Math.max(size - Number(range[2]), 0), last];
    answer.delete('content-length');
    if (start > end) {
      answer.set('content-range', `bytes */${size}`);
      return new Response(null, { status: 416, headers: answer });
    }
    answer.set('content-range', `bytes ${start}-${end}/${size}`);
    return new Response(film.slice(start, end + 1), { status: 206, headers: answer });
  },
};
