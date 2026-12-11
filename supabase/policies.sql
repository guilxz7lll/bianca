-- =====================================================================
-- BIANCA - 2/3 - policies.sql  (RLS: quem vê e quem altera o quê)
-- =====================================================================

alter table public.profiles           enable row level security;
alter table public.customer_addresses enable row level security;
alter table public.categories         enable row level security;
alter table public.products           enable row level security;
alter table public.product_variants   enable row level security;
alter table public.settings           enable row level security;
alter table public.opening_hours      enable row level security;
alter table public.gallery_photos     enable row level security;
alter table public.dining_tables      enable row level security;
alter table public.orders             enable row level security;
alter table public.order_items        enable row level security;
alter table public.payments           enable row level security;
alter table public.bill_requests      enable row level security;
alter table public.delivery_tracking  enable row level security;

-- ---------- PERFIS ----------
create policy profiles_select on public.profiles for select
  using (id = auth.uid() or public.auth_role() = 'admin');
create policy profiles_update_own on public.profiles for update
  using (id = auth.uid()) with check (id = auth.uid());   -- role/active protegidos pelo gatilho
create policy profiles_admin_all on public.profiles for all
  using (public.auth_role() = 'admin') with check (public.auth_role() = 'admin');

-- ---------- ENDEREÇOS ----------
create policy addr_owner on public.customer_addresses for all
  using (customer_id = auth.uid()) with check (customer_id = auth.uid());

-- ---------- CATÁLOGO (público lê o que está ativo; admin edita tudo) ----------
create policy categories_read on public.categories for select
  using (active or public.auth_role() is not null);
create policy categories_admin on public.categories for all
  using (public.auth_role() = 'admin') with check (public.auth_role() = 'admin');

create policy products_read on public.products for select
  using (active or public.auth_role() is not null);
create policy products_admin on public.products for all
  using (public.auth_role() = 'admin') with check (public.auth_role() = 'admin');

create policy variants_read on public.product_variants for select
  using (active or public.auth_role() is not null);
create policy variants_admin on public.product_variants for all
  using (public.auth_role() = 'admin') with check (public.auth_role() = 'admin');

create policy gallery_read on public.gallery_photos for select
  using (active or public.auth_role() is not null);
create policy gallery_admin on public.gallery_photos for all
  using (public.auth_role() = 'admin') with check (public.auth_role() = 'admin');

create policy hours_read on public.opening_hours for select using (true);
create policy hours_admin on public.opening_hours for all
  using (public.auth_role() = 'admin') with check (public.auth_role() = 'admin');

-- Nunca guarde segredos aqui (o Access Token do Mercado Pago fica nos Secrets das Edge Functions).
create policy settings_read on public.settings for select using (true);
create policy settings_admin on public.settings for all
  using (public.auth_role() = 'admin') with check (public.auth_role() = 'admin');

-- ---------- MESAS (o token do QR não pode ser listado pelo público) ----------
create policy tables_staff_read on public.dining_tables for select
  using (public.auth_role() is not null);
create policy tables_admin on public.dining_tables for all
  using (public.auth_role() = 'admin') with check (public.auth_role() = 'admin');

-- ---------- PEDIDOS (leitura por política; escrita só pelas funções) ----------
create policy orders_read on public.orders for select using (
  customer_id = auth.uid()
  or public.auth_role() in ('admin','cozinha','atendente')
  or (public.auth_role() = 'entregador' and channel = 'delivery'
      and (courier_id = auth.uid() or (status = 'ready' and courier_id is null)))
);
create policy orders_admin_delete on public.orders for delete
  using (public.auth_role() = 'admin');

create policy items_read on public.order_items for select
  using (exists (select 1 from public.orders o where o.id = order_id));
create policy payments_read on public.payments for select
  using (exists (select 1 from public.orders o where o.id = order_id));

-- ---------- CONTA ----------
create policy bills_read on public.bill_requests for select
  using (requested_by = auth.uid() or public.auth_role() in ('atendente','admin'));

-- ---------- ROTA DO ENTREGADOR ----------
create policy track_read on public.delivery_tracking for select
  using (exists (select 1 from public.orders o where o.id = order_id));
create policy track_insert on public.delivery_tracking for insert
  with check (courier_id = auth.uid() and exists (
    select 1 from public.orders o where o.id = order_id and o.courier_id = auth.uid() and o.status = 'delivering'));
create policy track_update on public.delivery_tracking for update
  using (courier_id = auth.uid()) with check (courier_id = auth.uid());

-- ---------- TEMPO REAL ----------
alter publication supabase_realtime add table public.orders, public.bill_requests,
  public.delivery_tracking, public.dining_tables;

-- ---------- FOTOS DOS PRODUTOS (bucket público; só admin envia) ----------
insert into storage.buckets (id, name, public) values ('produtos','produtos', true) on conflict do nothing;
create policy produtos_admin_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'produtos' and public.auth_role() = 'admin');
create policy produtos_admin_update on storage.objects for update to authenticated
  using (bucket_id = 'produtos' and public.auth_role() = 'admin');
create policy produtos_admin_delete on storage.objects for delete to authenticated
  using (bucket_id = 'produtos' and public.auth_role() = 'admin');
