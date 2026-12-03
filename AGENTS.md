<!-- LOVABLE:BEGIN -->
> [!IMPORTANT]
> This project is connected to [Lovable](https://lovable.dev). Avoid rewriting
> published git history — force pushing, or rebasing/amending/squashing commits
> that are already pushed — as it rewrites history on Lovable's side and the
> user will likely lose their project history.
>
> Commits you push to the connected branch sync back to Lovable and show up in
> the editor, so keep the branch in a working state.
<!-- LOVABLE:END -->

- Resolve portal access from the verified Auth user and current RLS-scoped admin/professional authorization, never from signup metadata or cached staff roles; allowlisting before signup must not require role promotion at login.
- Recurring card finance must use explicit installment-to-receivable/entry links, immutable fee snapshots, and isolated PostgreSQL tests; legacy appointment matching cannot identify recurring installments safely.
- Production finance migrations are staged under docs/production-migrations until the migration tool targets the application's verified backend; never apply them to the environment-driven divergent database.
