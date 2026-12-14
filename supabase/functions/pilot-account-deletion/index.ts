import { pilotAccountDeletionConfig, pilotAccountDeletionHandler } from '../_shared/pilot-account-deletion.ts';

Deno.serve(pilotAccountDeletionHandler(pilotAccountDeletionConfig(key => Deno.env.get(key))));
