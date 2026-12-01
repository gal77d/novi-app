import { handleRequest } from './handler.mjs';
Deno.serve((req: Request) => handleRequest(req, { env: (name: string) => Deno.env.get(name) }));
