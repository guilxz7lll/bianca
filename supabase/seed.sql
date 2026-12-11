-- =====================================================================
-- BIANCA - 3/3 - seed.sql  (dados FICTÍCIOS, todos com is_demo = true)
-- Rode UMA vez. Para apagar: painel admin > "Apagar dados de demonstração"
-- (ou no SQL Editor: delete ... where is_demo).
-- =====================================================================

-- Configurações do negócio (dados reais informados + valores de exemplo editáveis)
insert into public.settings (key, value) values
  ('store_name',     '"Pizzaria e Panificadora Bianca"'),
  ('whatsapp',       '"5592993100167"'),
  ('phone_display',  '"(92) 99310-0167"'),
  ('address',        '"Av. Cel. Janary Nunes, 36 - Santa Maria, Nova Olinda do Norte - AM, 69230-000"'),
  ('plus_code',      '"4W55+74"'),
  ('google_rating',  '{"value":4.3,"count":219}'),
  ('praise_points',  '["Pizzas","Sanduíches","Sucos","Panificadora","Espaço amplo e confortável","Ambiente acolhedor"]'),
  ('delivery_fee',   '5'),          -- exemplo
  ('min_order',      '20'),         -- exemplo
  ('mercadopago',    '{"mode":"sandbox","public_key":""}')   -- só a chave PÚBLICA
on conflict (key) do nothing;

-- Categorias
insert into public.categories (name, slug, sort_order, is_demo) values
  ('Pizzas','pizzas',1,true), ('Lanches','lanches',2,true),
  ('Padaria','padaria',3,true), ('Bebidas','bebidas',4,true)
on conflict (slug) do nothing;

-- Produtos
insert into public.products (category_id, name, description, price, sort_order, is_demo)
select c.id, p.name, p.descr, p.price, p.ord, true
from (values
  ('pizzas','Margherita','Molho de tomate, mussarela e manjericão',39.90,1),
  ('pizzas','Calabresa','Calabresa fatiada, cebola e mussarela',42.90,2),
  ('pizzas','Frango com Catupiry','Frango desfiado e catupiry',46.90,3),
  ('pizzas','Portuguesa','Presunto, ovo, cebola, ervilha e mussarela',46.90,4),
  ('lanches','X-Burguer','Pão, hambúrguer, queijo e salada',18.00,1),
  ('lanches','X-Salada','Pão, hambúrguer, queijo, alface e tomate',20.00,2),
  ('lanches','Misto Quente','Pão, presunto e queijo na chapa',10.00,3),
  ('padaria','Pão Francês (unidade)','Quentinho, saindo do forno',0.80,1),
  ('padaria','Pão de Queijo (porção)','Porção com 6 unidades',9.00,2),
  ('padaria','Bolo de Chocolate (fatia)','Fatia com cobertura',7.00,3),
  ('bebidas','Suco de Cupuaçu','Copo 400 ml',8.00,1),
  ('bebidas','Suco de Laranja','Copo 400 ml',8.00,2),
  ('bebidas','Refrigerante Lata','350 ml',6.00,3),
  ('bebidas','Água Mineral','500 ml',3.00,4)
) as p(slug, name, descr, price, ord)
join public.categories c on c.slug = p.slug;

-- Tamanhos das pizzas
insert into public.product_variants (product_id, name, price, sort_order, is_demo)
select pr.id, v.name, round(pr.price * v.mult, 2), v.ord, true
from public.products pr
cross join (values ('Média',1.0,1),('Grande',1.35,2)) as v(name, mult, ord)
where pr.is_demo and pr.category_id = (select id from public.categories where slug = 'pizzas');

-- Mesas (cada uma ganha seu qr_token único automaticamente)
insert into public.dining_tables (number, label, seats, is_demo)
select n, 'Mesa ' || n, 4, true from generate_series(1,8) as n
on conflict (number) do nothing;

-- Horários (exemplo)
insert into public.opening_hours (weekday, opens, closes, closed, is_demo)
select d, '07:00', '22:00', false, true from generate_series(0,6) as d;

-- Galeria (espaços reservados)
insert into public.gallery_photos (caption, sort_order, is_demo) values
  ('Pizzas',1,true), ('Padaria',2,true), ('Lanches',3,true), ('Ambiente',4,true);

-- Pedidos de exemplo para testar a cozinha
with o as (
  insert into public.orders (channel, status, customer_name, customer_phone, address,
                             subtotal, delivery_fee, total, payment_method, payment_status, is_demo)
  values
    ('delivery','new','Cliente Exemplo 1','92999990001','{"street":"Rua Exemplo","number":"10","neighborhood":"Centro"}',
      42.90,5,47.90,'pix','approved',true),
    ('delivery','preparing','Cliente Exemplo 2','92999990002','{"street":"Av. Exemplo","number":"22","neighborhood":"Santa Maria"}',
      46.90,5,51.90,'credit_card','approved',true)
  returning id, subtotal
)
insert into public.order_items (order_id, name, variant_name, unit_price, quantity)
select id, case when subtotal = 42.90 then 'Calabresa' else 'Frango com Catupiry' end, 'Média', subtotal, 1 from o;

with t as (
  insert into public.orders (channel, status, customer_name, table_id, subtotal, total, is_demo)
  select 'table','ready','Mesa 3', id, 20.00, 20.00, true from public.dining_tables where number = 3
  returning id
)
insert into public.order_items (order_id, name, unit_price, quantity)
select id, 'X-Salada', 20.00, 1 from t;
