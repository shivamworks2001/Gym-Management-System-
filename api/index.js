import portal from '../worker/index.js';

export default {
  fetch(request) {
    if (!process.env.SUPABASE_URL || !process.env.SUPABASE_PUBLISHABLE_KEY) {
      return Response.json({ error: 'Configure SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY in Vercel, then redeploy.' }, { status: 503 });
    }
    return portal.fetch(request, {
      SUPABASE_URL: process.env.SUPABASE_URL,
      SUPABASE_SECRET_KEY: process.env.SUPABASE_SECRET_KEY,
      SUPABASE_PUBLISHABLE_KEY: process.env.SUPABASE_PUBLISHABLE_KEY,
    });
  },
};
