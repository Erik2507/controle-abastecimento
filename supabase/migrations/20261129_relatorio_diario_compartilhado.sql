-- Relatório diário único e compartilhado entre abastecedores.
-- Consolida relatórios duplicados sem perder abastecimentos ou metadados.

BEGIN;

CREATE TABLE IF NOT EXISTS public.reports_duplicados_arquivados (
  id uuid PRIMARY KEY,
  relatorio_principal_id uuid NOT NULL,
  dados jsonb NOT NULL,
  arquivado_em timestamptz NOT NULL DEFAULT now()
);
REVOKE ALL ON TABLE public.reports_duplicados_arquivados FROM PUBLIC, anon, authenticated;

CREATE TEMP TABLE _glp_report_merge_map ON COMMIT DROP AS
WITH report_counts AS (
  SELECT
    r.id,
    r.data_turno,
    r.created_at,
    COUNT(a.id) AS quantidade_abastecimentos
  FROM public.reports r
  LEFT JOIN public.abastecimentos a ON a.report_id = r.id
  GROUP BY r.id, r.data_turno, r.created_at
),
ranked AS (
  SELECT
    id,
    FIRST_VALUE(id) OVER (
      PARTITION BY data_turno
      ORDER BY quantidade_abastecimentos DESC, created_at ASC NULLS LAST, id
    ) AS relatorio_principal_id
  FROM report_counts
)
SELECT id AS relatorio_id, relatorio_principal_id
FROM ranked;

-- Guarda os dados originais dos relatórios que serão absorvidos.
INSERT INTO public.reports_duplicados_arquivados
  (id, relatorio_principal_id, dados)
SELECT r.id, m.relatorio_principal_id, to_jsonb(r)
FROM public.reports r
JOIN _glp_report_merge_map m ON m.relatorio_id = r.id
WHERE m.relatorio_id <> m.relatorio_principal_id
ON CONFLICT (id) DO NOTHING;

-- Transfere todos os abastecimentos para o relatório principal da data.
UPDATE public.abastecimentos a
SET report_id = m.relatorio_principal_id
FROM _glp_report_merge_map m
WHERE a.report_id = m.relatorio_id
  AND m.relatorio_id <> m.relatorio_principal_id;

-- Preserva o status mais restritivo e a conferência somente se todos
-- os relatórios daquela data já estavam conferidos.
UPDATE public.reports principal
SET
  status = CASE
    WHEN EXISTS (
      SELECT 1 FROM public.reports r
      WHERE r.data_turno = principal.data_turno AND r.status = 'enviado'
    ) THEN 'enviado'
    ELSE 'aberta'
  END,
  sent_at = (
    SELECT MAX(r.sent_at) FROM public.reports r
    WHERE r.data_turno = principal.data_turno
  ),
  checked = (
    SELECT BOOL_AND(r.checked) FROM public.reports r
    WHERE r.data_turno = principal.data_turno
  ),
  checked_at = CASE
    WHEN (
      SELECT BOOL_AND(r.checked) FROM public.reports r
      WHERE r.data_turno = principal.data_turno
    ) THEN (
      SELECT MAX(r.checked_at) FROM public.reports r
      WHERE r.data_turno = principal.data_turno
    )
    ELSE NULL
  END
WHERE principal.id IN (
  SELECT DISTINCT relatorio_principal_id FROM _glp_report_merge_map
);

-- Remove apenas os registros duplicados de reports; os originais ficam arquivados
-- e todos os abastecimentos permanecem na tabela abastecimentos.
DELETE FROM public.reports r
USING _glp_report_merge_map m
WHERE r.id = m.relatorio_id
  AND m.relatorio_id <> m.relatorio_principal_id;

CREATE UNIQUE INDEX IF NOT EXISTS reports_data_turno_unico_idx
  ON public.reports (data_turno);

-- O abastecedor pode consultar somente o relatório aberto do dia.
DROP POLICY IF EXISTS "Consultar relatórios autorizados" ON public.reports;
CREATE POLICY "Consultar relatório diário compartilhado"
ON public.reports
FOR SELECT
TO authenticated
USING (
  is_analyst()
  OR (
    is_abastecedor()
    AND status = 'aberta'
    AND data_turno = (now() AT TIME ZONE 'America/Sao_Paulo')::date
  )
);

-- A criação passa pela função segura abaixo, que faz UPSERT atômico.
DROP POLICY IF EXISTS "Abastecedor cria próprio relatório" ON public.reports;
DROP POLICY IF EXISTS "Abastecedor atualiza próprio relatório aberto" ON public.reports;

-- Todos os abastecedores autorizados podem inserir no relatório diário aberto.
DROP POLICY IF EXISTS "Abastecedor registra abastecimento" ON public.abastecimentos;
CREATE POLICY "Abastecedor registra no relatório diário"
ON public.abastecimentos
FOR INSERT
TO authenticated
WITH CHECK (
  is_abastecedor()
  AND abastecedor_no_horario()
  AND EXISTS (
    SELECT 1
    FROM public.reports r
    WHERE r.id = abastecimentos.report_id
      AND r.status = 'aberta'
      AND r.data_turno = (now() AT TIME ZONE 'America/Sao_Paulo')::date
  )
);

-- Abastecedores consultam os lançamentos do relatório aberto compartilhado.
DROP POLICY IF EXISTS "Consultar abastecimentos autorizados" ON public.abastecimentos;
CREATE POLICY "Consultar abastecimentos do relatório diário"
ON public.abastecimentos
FOR SELECT
TO authenticated
USING (
  is_analyst()
  OR (
    is_abastecedor()
    AND EXISTS (
      SELECT 1
      FROM public.reports r
      WHERE r.id = abastecimentos.report_id
        AND r.status = 'aberta'
        AND r.data_turno = (now() AT TIME ZONE 'America/Sao_Paulo')::date
    )
  )
);

-- Cria ou recupera o relatório do dia sem corrida entre abastecedores.
CREATE OR REPLACE FUNCTION public.obter_relatorio_diario_glp()
RETURNS public.reports
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_relatorio public.reports;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_abastecedor() THEN
    RAISE EXCEPTION 'Apenas abastecedores autenticados podem obter o relatório diário.';
  END IF;

  IF NOT public.abastecedor_no_horario() THEN
    RAISE EXCEPTION 'Fora da janela autorizada para abastecimento.';
  END IF;

  INSERT INTO public.reports (data_turno, status, owner_id)
  VALUES (
    (now() AT TIME ZONE 'America/Sao_Paulo')::date,
    'aberta',
    auth.uid()
  )
  ON CONFLICT (data_turno)
  DO UPDATE SET data_turno = EXCLUDED.data_turno
  RETURNING * INTO v_relatorio;

  IF v_relatorio.status <> 'aberta' THEN
    RAISE EXCEPTION 'O relatório diário já foi fechado.';
  END IF;

  RETURN v_relatorio;
END;
$$;

REVOKE ALL ON FUNCTION public.obter_relatorio_diario_glp() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.obter_relatorio_diario_glp() TO authenticated;

COMMIT;
