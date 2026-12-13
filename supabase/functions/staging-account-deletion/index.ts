import { accountDeletionConfig, accountDeletionHandler } from '../_shared/account-deletion.ts';

Deno.serve(accountDeletionHandler(accountDeletionConfig(key => Deno.env.get(key))));
