-- =====================================================================
-- BIANCA - 1/3 - schema.sql  (tabelas, funções e gatilhos)
-- Ordem de execução no SQL Editor do Supabase: schema.sql -> policies.sql -> seed.sql
-- =====================================================================

-- ---------- TIPOS ----------
create type app_role       as enum ('admin','cozinha','atendente','entregador');
create type order_status   as enum ('new','preparing','ready','delivering','completed','cancelled');
create type order_channel  as enum ('delivery','table','pickup');
create type payment_method as enum ('pix','credit_card','debit_card','cash','pos_card');
create type payment_status as enum ('pending','approved','rejected','refunded','cancelled');
create type table_status   as enum ('free','occupied','bill_requested');
create type bill_status    as enum ('pending','attended','cancelled');

-- ---------- FUNÇÕES BASE ----------
create or replace function public.set_updated_at() returns trigger
language plpgsql as $$ begin new.updated_at := now(); return new; end $$;

-- ---------- PERFIS (cliente = role nulo; equipe = role preenchido) ----------
create table public.profiles (
  id         uuid primary key references auth.users(id) on delete cascade,
  full_name  text not null default '',
  phone      text,
  role       app_role,
  active     boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger trg_profiles_updated before update on public.profiles
  for each row execute function public.set_updated_at();

-- papel do usuário logado (nulo = cliente ou inativo)
create or replace function public.auth_role() returns app_role
language sql stable security definer set search_path = public as $$
  select role from public.profiles where id = auth.uid() and active
$$;

-- só admin altera role/active (o SQL Editor, sem auth.uid(), pode: é assim que nasce o 1º admin)
create or replace function public.protect_profile() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null
     and (new.role is distinct from old.role or new.active is distinct from old.active)
     and public.auth_role() is distinct from 'admin' then
    raise exception 'Apenas o administrador altera perfil de acesso.';
  end if;
  return new;
end $$;
create trigger trg_profiles_protect before update on public.profiles
  for each row execute function public.protect_profile();

-- cria o perfil automaticamente (também para clientes anônimos da mesa)
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, full_name, phone)
  values (new.id, coalesce(new.raw_user_meta_data->>'full_name',''), new.phone)
  on conflict (id) do nothing;
  return new;
end $$;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- ---------- ENDEREÇOS DOS CLIENTES ----------
create table public.customer_addresses (
  id           uuid primary key default gen_random_uuid(),
  customer_id  uuid not null references public.profiles(id) on delete cascade,
  label        text not null default 'Casa',
  street       text not null,
  number       text,
  neighborhood text,
  reference    text,
  lat          double precision,
  lng          double precision,
  is_default   boolean not null default false,
  created_at   timestamptz not null default now()
);

-- ---------- CARDÁPIO ----------
create table public.categories (
  id         uuid primary key default gen_random_uuid(),
  name       text not null,
  slug       text not null unique,
  sort_order int  not null default 0,
  active     boolean not null default true,
  is_demo    boolean not null default false,
  created_at timestamptz not null default now()
);

create table public.products (
  id          uuid primary key default gen_random_uuid(),
  category_id uuid not null references public.categories(id),
  name        text not null,
  description text,
  price       numeric(10,2) not null check (price >= 0),   -- preço base (ou "a partir de")
  image_url   text,
  active      boolean not null default true,                -- aparece no cardápio
  available   boolean not null default true,                -- em estoque hoje
  sort_order  int  not null default 0,
  is_demo     boolean not null default false,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index on public.products (category_id, sort_order);
create trigger trg_products_updated before update on public.products
  for each row execute function public.set_updated_at();

-- tamanhos/variações (ex.: Média, Grande). Se existir, o preço vem daqui.
create table public.product_variants (
  id         uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id) on delete cascade,
  name       text not null,
  price      numeric(10,2) not null check (price >= 0),
  sort_order int  not null default 0,
  active     boolean not null default true,
  is_demo    boolean not null default false
);

-- ---------- CONFIGURAÇÕES, HORÁRIOS E GALERIA ----------
create table public.settings (
  key        text primary key,
  value      jsonb not null,
  updated_at timestamptz not null default now()
);
create trigger trg_settings_updated before update on public.settings
  for each row execute function public.set_updated_at();

create table public.opening_hours (
  id       uuid primary key default gen_random_uuid(),
  weekday  smallint not null check (weekday between 0 and 6),  -- 0 = domingo
  opens    time,
  closes   time,
  closed   boolean not null default false,
  is_demo  boolean not null default false
);

create table public.gallery_photos (
  id         uuid primary key default gen_random_uuid(),
  image_url  text,
  caption    text,
  sort_order int not null default 0,
  active     boolean not null default true,
  is_demo    boolean not null default false
);

-- ---------- MESAS (o QR leva o token secreto, nunca o número) ----------
create table public.dining_tables (
  id       uuid primary key default gen_random_uuid(),
  number   int  not null unique,
  label    text,
  seats    int  not null default 4,
  qr_token text not null unique default replace(gen_random_uuid()::text,'-',''),
  status   table_status not null default 'free',
  is_demo  boolean not null default false
);

-- ---------- PEDIDOS ----------
create sequence public.order_code_seq start 1001;

create table public.orders (
  id             uuid primary key default gen_random_uuid(),
  code           text not null unique default ('BIA-' || nextval('public.order_code_seq')::text),
  channel        order_channel not null,
  status         order_status  not null default 'new',
  customer_id    uuid references public.profiles(id) on delete set null,
  customer_name  text not null,
  customer_phone text,
  table_id       uuid references public.dining_tables(id) on delete set null,
  address        jsonb,                       -- {street, number, neighborhood, reference, lat, lng}
  notes          text,
  subtotal       numeric(10,2) not null default 0,
  delivery_fee   numeric(10,2) not null default 0,
  total          numeric(10,2) not null default 0,
  payment_method payment_method,
  payment_status payment_status not null default 'pending',
  courier_id     uuid references public.profiles(id) on delete set null,
  preparing_at   timestamptz,
  ready_at       timestamptz,
  completed_at   timestamptz,
  cancelled_at   timestamptz,
  is_demo        boolean not null default false,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);
create index on public.orders (status, created_at);
create index on public.orders (customer_id);
create trigger trg_orders_updated before update on public.orders
  for each row execute function public.set_updated_at();

create table public.order_items (
  id           uuid primary key default gen_random_uuid(),
  order_id     uuid not null references public.orders(id) on delete cascade,
  product_id   uuid references public.products(id) on delete set null,
  variant_id   uuid references public.product_variants(id) on delete set null,
  name         text not null,                 -- cópia do nome na hora do pedido
  variant_name text,
  unit_price   numeric(10,2) not null,
  quantity     int not null check (quantity between 1 and 50),
  note         text,
  line_total   numeric(10,2) generated always as (unit_price * quantity) stored
);
create index on public.order_items (order_id);

-- ---------- PAGAMENTOS (escritos só pelas Edge Functions do Mercado Pago) ----------
create table public.payments (
  id                  uuid primary key default gen_random_uuid(),
  order_id            uuid not null references public.orders(id) on delete cascade,
  provider            text not null default 'mercadopago',
  provider_payment_id text unique,
  method              payment_method not null,
  status              payment_status not null default 'pending',
  amount              numeric(10,2) not null,
  pix_qr_code         text,                   -- imagem base64 do QR
  pix_copy_paste      text,                   -- "copia e cola"
  raw                 jsonb,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now()
);
create trigger trg_payments_updated before update on public.payments
  for each row execute function public.set_updated_at();

-- ---------- PEDIDO DE CONTA ----------
create table public.bill_requests (
  id           uuid primary key default gen_random_uuid(),
  table_id     uuid not null references public.dining_tables(id) on delete cascade,
  requested_by uuid references public.profiles(id) on delete set null,
  status       bill_status not null default 'pending',
  attended_by  uuid references public.profiles(id) on delete set null,
  created_at   timestamptz not null default now(),
  attended_at  timestamptz
);
create unique index one_pending_bill_per_table on public.bill_requests (table_id) where status = 'pending';

-- ---------- ROTA DO ENTREGADOR (1 linha por pedido, atualizada a cada poucos segundos) ----------
create table public.delivery_tracking (
  order_id   uuid primary key references public.orders(id) on delete cascade,
  courier_id uuid not null references public.profiles(id),
  lat        double precision not null,
  lng        double precision not null,
  heading    real,
  updated_at timestamptz not null default now()
);

-- =====================================================================
-- FUNÇÕES (o front nunca grava pedido direto: o preço é calculado aqui)
-- =====================================================================

-- dados públicos da mesa a partir do token do QR
create or replace function public.get_table_by_token(p_token text)
returns table (id uuid, number int, label text)
language sql stable security definer set search_path = public as $$
  select id, number, label from public.dining_tables where qr_token = p_token
$$;

-- cria o pedido (delivery, mesa ou retirada)
-- p_items: [{"product_id":"...","variant_id":"..." | null,"quantity":2,"note":"sem cebola"}]
create or replace function public.create_order(
  p_channel        order_channel,
  p_items          jsonb,
  p_customer_name  text,
  p_customer_phone text default null,
  p_table_token    text default null,
  p_address        jsonb default null,
  p_payment_method payment_method default null,
  p_notes          text default null
) returns table (o_id uuid, o_code text, o_total numeric)
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_table uuid; v_order uuid; v_code text;
  v_sub numeric(10,2) := 0; v_fee numeric(10,2) := 0;
  it jsonb; prod record; var record; v_price numeric; v_vname text; v_qty int;
begin
  if v_uid is null then raise exception 'Entre na sua conta ou escaneie o QR da mesa.'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'A sacola está vazia.';
  end if;
  if coalesce(trim(p_customer_name),'') = '' then raise exception 'Informe seu nome.'; end if;

  if p_channel = 'table' then
    select id into v_table from public.dining_tables where qr_token = p_table_token;
    if v_table is null then raise exception 'Mesa inválida. Escaneie o QR novamente.'; end if;
    update public.dining_tables set status = 'occupied' where id = v_table and status = 'free';
  elsif p_channel = 'delivery' then
    if p_address is null then raise exception 'Informe o endereço de entrega.'; end if;
    v_fee := coalesce((select (value #>> '{}')::numeric from public.settings where key = 'delivery_fee'), 0);
  end if;

  insert into public.orders (channel, customer_id, customer_name, customer_phone, table_id,
                             address, notes, payment_method)
  values (p_channel, v_uid, trim(p_customer_name), p_customer_phone, v_table,
          p_address, p_notes, p_payment_method)
  returning id, code into v_order, v_code;

  for it in select * from jsonb_array_elements(p_items) loop
    v_qty := greatest(1, least(50, coalesce((it->>'quantity')::int, 1)));
    select * into prod from public.products
     where id = (it->>'product_id')::uuid and active and available;
    if not found then raise exception 'Um dos itens não está disponível.'; end if;

    v_price := prod.price; v_vname := null;
    if nullif(it->>'variant_id','') is not null then
      select * into var from public.product_variants
       where id = (it->>'variant_id')::uuid and product_id = prod.id and active;
      if not found then raise exception 'Tamanho indisponível para %.', prod.name; end if;
      v_price := var.price; v_vname := var.name;
    end if;

    insert into public.order_items (order_id, product_id, variant_id, name, variant_name, unit_price, quantity, note)
    values (v_order, prod.id, nullif(it->>'variant_id','')::uuid, prod.name, v_vname, v_price, v_qty, it->>'note');
    v_sub := v_sub + v_price * v_qty;
  end loop;

  update public.orders set subtotal = v_sub, delivery_fee = v_fee, total = v_sub + v_fee where id = v_order;
  return query select v_order, v_code, (v_sub + v_fee);
end $$;

-- muda o status respeitando as MESMAS transições do RestaurHub + quem pode fazer cada uma
create or replace function public.set_order_status(p_order uuid, p_status order_status)
returns void language plpgsql security definer set search_path = public as $$
declare r app_role := public.auth_role(); o public.orders%rowtype; ok boolean;
begin
  if r is null then raise exception 'Sem permissão.'; end if;
  select * into o from public.orders where id = p_order for update;
  if not found then raise exception 'Pedido não encontrado.'; end if;

  ok := case o.status
    when 'new'        then p_status in ('preparing','cancelled')
    when 'preparing'  then p_status in ('ready','cancelled')
    when 'ready'      then p_status in ('delivering','completed','cancelled')
    when 'delivering' then p_status in ('completed','cancelled')
    else false end;
  if not ok then raise exception 'Transição inválida: % -> %.', o.status, p_status; end if;
  if p_status = 'delivering' and o.channel <> 'delivery' then
    raise exception 'Só pedidos de entrega saem para entrega.';
  end if;

  if r = 'admin' then null;
  elsif r = 'cozinha'    and p_status in ('preparing','ready') then null;
  elsif r = 'atendente'  and (p_status = 'cancelled' or (p_status = 'completed' and o.channel <> 'delivery')) then null;
  elsif r = 'entregador' and p_status = 'completed' and o.channel = 'delivery' and o.courier_id = auth.uid() then null;
  else raise exception 'Seu perfil não pode fazer esta mudança.';
  end if;

  update public.orders set
    status       = p_status,
    preparing_at = case when p_status = 'preparing' then now() else preparing_at end,
    ready_at     = case when p_status = 'ready'     then now() else ready_at end,
    completed_at = case when p_status = 'completed' then now() else completed_at end,
    cancelled_at = case when p_status = 'cancelled' then now() else cancelled_at end
  where id = p_order;
end $$;

-- entregador pega um pedido pronto
create or replace function public.claim_delivery(p_order uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if public.auth_role() not in ('entregador','admin') then raise exception 'Sem permissão.'; end if;
  update public.orders set courier_id = auth.uid(), status = 'delivering'
   where id = p_order and channel = 'delivery' and status = 'ready' and courier_id is null;
  if not found then raise exception 'Este pedido não está mais disponível.'; end if;
end $$;

-- cliente na mesa pede a conta
create or replace function public.request_bill(p_table_token text) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_table uuid; v_id uuid;
begin
  if auth.uid() is null then raise exception 'Escaneie o QR da mesa.'; end if;
  select id into v_table from public.dining_tables where qr_token = p_table_token;
  if v_table is null then raise exception 'Mesa inválida.'; end if;
  select id into v_id from public.bill_requests where table_id = v_table and status = 'pending';
  if v_id is null then
    insert into public.bill_requests (table_id, requested_by) values (v_table, auth.uid()) returning id into v_id;
    update public.dining_tables set status = 'bill_requested' where id = v_table;
  end if;
  return v_id;
end $$;

-- atendente confirma que foi até a mesa
create or replace function public.attend_bill(p_request uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if public.auth_role() not in ('atendente','admin') then raise exception 'Sem permissão.'; end if;
  update public.bill_requests set status = 'attended', attended_by = auth.uid(), attended_at = now()
   where id = p_request and status = 'pending';
  update public.dining_tables set status = 'occupied'
   where id = (select table_id from public.bill_requests where id = p_request);
end $$;

-- atendente libera a mesa depois do pagamento
create or replace function public.free_table(p_table uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if public.auth_role() not in ('atendente','admin') then raise exception 'Sem permissão.'; end if;
  update public.bill_requests set status = 'attended', attended_by = auth.uid(), attended_at = now()
   where table_id = p_table and status = 'pending';
  update public.dining_tables set status = 'free' where id = p_table;
end $$;

-- botão "Apagar dados de demonstração" do painel (só admin)
create or replace function public.clear_demo_data() returns jsonb
language plpgsql security definer set search_path = public as $$
declare n_orders int; n_products int; n_cats int; n_tables int; n_other int := 0; n int;
begin
  if public.auth_role() <> 'admin' then raise exception 'Apenas o administrador.'; end if;
  delete from public.orders where is_demo;                       get diagnostics n_orders = row_count;
  delete from public.products where is_demo;                     get diagnostics n_products = row_count;
  delete from public.categories c where c.is_demo
     and not exists (select 1 from public.products p where p.category_id = c.id);  get diagnostics n_cats = row_count;
  delete from public.dining_tables where is_demo;                get diagnostics n_tables = row_count;
  delete from public.product_variants where is_demo;             get diagnostics n = row_count; n_other := n_other + n;
  delete from public.opening_hours where is_demo;                get diagnostics n = row_count; n_other := n_other + n;
  delete from public.gallery_photos where is_demo;               get diagnostics n = row_count; n_other := n_other + n;
  return jsonb_build_object('pedidos',n_orders,'produtos',n_products,'categorias',n_cats,'mesas',n_tables,'outros',n_other);
end $$;
