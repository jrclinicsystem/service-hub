INSERT INTO clients (id,name,whatsapp,birth_date) VALUES ('00000000-0000-4000-8000-000000000010','Paciente Fictícia','00000000000','2000-01-01');
INSERT INTO financial_access (user_id,role) VALUES
('00000000-0000-4000-8000-000000000011','admin'),
('00000000-0000-4000-8000-000000000012','finance'),
('00000000-0000-4000-8000-000000000013','reception'),
('00000000-0000-4000-8000-000000000014','professional');
INSERT INTO payment_methods (id,code,name,is_card,is_cash,is_active,sort_order) VALUES
('00000000-0000-4000-8000-000000000015','credit','Crédito fictício',true,false,true,1);
INSERT INTO payment_method_fees (id,payment_method_id,fee_percent,fixed_fee,installments_min,installments_max,effective_from)
VALUES ('00000000-0000-4000-8000-000000000017','00000000-0000-4000-8000-000000000015',3.49,0,1,12,'2000-01-01');
INSERT INTO cash_sessions (business_date,opened_by) VALUES ((now() AT TIME ZONE 'America/Fortaleza')::date,'00000000-0000-4000-8000-000000000011');
