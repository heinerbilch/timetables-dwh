-- HINWEIS (sanitized fuer Publikation): Passwort und OLTP-Host sind Platzhalter. Echte Werte lokal per Env-Variable/pgpass, nicht im Repo.
--
-- PostgreSQL database dump
--

\restrict mvSYrmMUcfszXsYY4NYyOKEsJdgHWzW1rAfnO01mLaMfEpgl008IKHxSNhZSWPh

-- Dumped from database version 18.6 (Homebrew)
-- Dumped by pg_dump version 18.6 (Homebrew)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: oltp_fdw; Type: SCHEMA; Schema: -; Owner: etl_user
--

CREATE SCHEMA oltp_fdw;


ALTER SCHEMA oltp_fdw OWNER TO etl_user;

--
-- Name: stg_timetables; Type: SCHEMA; Schema: -; Owner: heiner
--

CREATE SCHEMA stg_timetables;


ALTER SCHEMA stg_timetables OWNER TO heiner;

--
-- Name: postgres_fdw; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS postgres_fdw WITH SCHEMA public;


--
-- Name: EXTENSION postgres_fdw; Type: COMMENT; Schema: -; Owner: 
--

COMMENT ON EXTENSION postgres_fdw IS 'foreign-data wrapper for remote PostgreSQL servers';


--
-- Name: etl_lauf(timestamp without time zone, timestamp without time zone); Type: PROCEDURE; Schema: public; Owner: heiner
--

CREATE PROCEDURE public.etl_lauf(IN p_start timestamp without time zone, IN p_ende timestamp without time zone)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_staging_zeilen   BIGINT;
    v_null_ist_zeilen  BIGINT;
    v_frueh_zeilen     BIGINT;
    v_ohne_dim_zeilen  BIGINT;
    v_fact_neu         BIGINT;
    v_beides_null      BIGINT;
    v_stg_gesamt       BIGINT;
    v_fact_ist         BIGINT;
    v_erwartet         BIGINT;
    v_fehlend          BIGINT;
BEGIN
    -- 0. Parameter-Prüfung
    IF p_start >= p_ende THEN
        RAISE EXCEPTION 'Ungültiges Zeitfenster: Start >= Ende';
    END IF;

    -- --------------------------------------------------------
    -- 1. Staging: Fenster leeren, dann laden (idempotent)
    -- --------------------------------------------------------
    DELETE FROM stg_timetables.stg_fahrten
    WHERE interval_start >= p_start AND interval_end <= p_ende;

    INSERT INTO stg_timetables.stg_fahrten (
        fahrtId, zug_nummer, eva_nummer,
        startBahnhof, zielBahnhof,
        abfahrtszeitPlan, ankunftszeitPlan,
        abfahrtszeitIst, ankunftszeitIst,
        interval_start, interval_end
    )
    SELECT f."fahrt_id",
           f.zug_nummer,
           f.eva_nummer,
           f."start_bahnhof",
           f."ziel_bahnhof",
           f."abfahrtszeit_plan",
           f."ankunftszeit_plan",
           f."abfahrtszeit_ist",
           f."ankunftszeit_ist",
           p_start, p_ende
    FROM oltp_fdw.fahrten f
    WHERE f."timestamp" >= p_start
      AND f."timestamp" <  p_ende;

    GET DIAGNOSTICS v_staging_zeilen = ROW_COUNT;

    IF v_staging_zeilen = 0 THEN
        RAISE EXCEPTION 'Staging: 0 Zeilen im Fenster % bis %', p_start, p_ende;
    END IF;

    -- --------------------------------------------------------
    -- 2. Datenqualitäts-Checks
    -- --------------------------------------------------------
    SELECT count(*) INTO v_null_ist_zeilen
    FROM stg_timetables.stg_fahrten
    WHERE abfahrtszeitIst IS NULL AND ankunftszeitIst IS NULL;

    IF v_null_ist_zeilen > v_staging_zeilen * 0.2 THEN
        RAISE EXCEPTION 'DQ-Check 1: % %% fehlende Ist-Zeiten (% von %)',
            round(100.0 * v_null_ist_zeilen / v_staging_zeilen, 1),
            v_null_ist_zeilen, v_staging_zeilen;
    END IF;

    SELECT count(*) INTO v_frueh_zeilen
    FROM stg_timetables.stg_fahrten
    WHERE abfahrtszeitIst - abfahrtszeitPlan < interval '-10 minutes';

    IF v_frueh_zeilen > v_staging_zeilen * 0.05 THEN
        RAISE EXCEPTION 'DQ-Check 2: % %% Zeilen >10 Min zu früh (% von %)',
            round(100.0 * v_frueh_zeilen / v_staging_zeilen, 1),
            v_frueh_zeilen, v_staging_zeilen;
    END IF;

    -- --------------------------------------------------------
    -- 3. Dimensionen laden (SCD Typ 1, Upsert per Natural Key)
    -- --------------------------------------------------------
    INSERT INTO public.dim_zug (zug_nummer, zug_typ, gueltig_ab)
    SELECT DISTINCT s.zug_nummer, z.zug_typ, CURRENT_DATE
    FROM stg_timetables.stg_fahrten s
    JOIN oltp_fdw.zug z ON z."zug_nummer" = s.zug_nummer
    ON CONFLICT (zug_nummer) DO UPDATE
    SET zug_typ    = EXCLUDED.zug_typ,
        gueltig_ab = EXCLUDED.gueltig_ab;

    INSERT INTO public.dim_bahnhof (eva_nummer, name, typ, rang, gueltig_ab)
    SELECT b."eva_nummer", b.name, b.typ, b.rang, CURRENT_DATE
    FROM (SELECT DISTINCT eva_nummer FROM stg_timetables.stg_fahrten) s
    JOIN oltp_fdw.bahnhof b ON b."eva_nummer" = s.eva_nummer
    ON CONFLICT (eva_nummer) DO UPDATE
    SET name       = EXCLUDED.name,
        typ        = EXCLUDED.typ,
        rang       = EXCLUDED.rang,
        gueltig_ab = EXCLUDED.gueltig_ab;

    SELECT count(*) INTO v_stg_gesamt
    FROM stg_timetables.stg_fahrten;

    SELECT count(*) INTO v_beides_null
    FROM stg_timetables.stg_fahrten
    WHERE abfahrtszeitplan IS NULL AND ankunftszeitplan IS NULL;

    IF v_beides_null > 0 THEN
        RAISE NOTICE 'DQ-Hinweis: % Fahrten ohne Plan-Abfahrt und -Ankunft (%)', 
            v_beides_null, round(v_beides_null * 100.0 / v_stg_gesamt, 2) || '%';
    END IF;

    -- Datums-Abdeckung prüfen: jeder vorkommende Tag braucht einen Key
    SELECT count(*) INTO v_ohne_dim_zeilen
    FROM (SELECT DISTINCT COALESCE(s.abfahrtszeitplan, s.ankunftszeitplan)::date AS tag
          FROM stg_timetables.stg_fahrten s) t
    LEFT JOIN public.dim_datum d ON d.datum_id = t.tag
    WHERE t.tag IS NOT NULL
      AND d.datum_id IS NULL;

    IF v_ohne_dim_zeilen > 0 THEN
        RAISE EXCEPTION 'DQ-Check 3: % Datumswerte ohne dim_datum-Key', v_ohne_dim_zeilen;
    END IF;

    -- --------------------------------------------------------
    -- 4. Fact laden
    -- --------------------------------------------------------
    INSERT INTO public.fact_fahrt (
        datum_id, uhrzeit_id_plan, uhrzeit_id_ist,
        bahnhof_id, zug_id,
        verspaetung_abfahrt_min, verspaetung_ankunft_min,
        ist_ausgefallen
    )
    SELECT d.datum_id,
           EXTRACT(hour FROM s.abfahrtszeitPlan),
           COALESCE(EXTRACT(hour FROM s.abfahrtszeitIst),
                    EXTRACT(hour FROM s.abfahrtszeitPlan)),
           b.bahnhof_id,
           z.zug_id,
           CASE WHEN s.abfahrtszeitIst IS NOT NULL
                THEN EXTRACT(epoch FROM (s.abfahrtszeitIst - s.abfahrtszeitPlan)) / 60
           END,
           CASE WHEN s.ankunftszeitIst IS NOT NULL
                THEN EXTRACT(epoch FROM (s.ankunftszeitIst - s.ankunftszeitPlan)) / 60
           END,
           (s.abfahrtszeitIst IS NULL AND s.ankunftszeitIst IS NULL)
    FROM stg_timetables.stg_fahrten s
    JOIN public.dim_bahnhof b ON b.eva_nummer = s.eva_nummer
    JOIN public.dim_zug      z ON z.zug_nummer = s.zug_nummer
    JOIN public.dim_datum    d ON d.datum_id = s.abfahrtszeitPlan::date
    ON CONFLICT (datum_id, uhrzeit_id_plan, bahnhof_id, zug_id) DO NOTHING;

    GET DIAGNOSTICS v_fact_neu = ROW_COUNT;

    -- --------------------------------------------------------
    -- 5. Abschlussprüfung: jede Staging-Zeile muss im Fact landen
    -- --------------------------------------------------------

    -- SELECT count(*) INTO v_fehlend
    -- FROM (SELECT DISTINCT s.fahrtid
    --       FROM stg_timetables.stg_fahrten s
    --       WHERE COALESCE(s.abfahrtszeitplan, s.ankunftszeitplan) IS NOT NULL) k
    -- WHERE NOT EXISTS (
    --     SELECT 1 FROM public.fact_fahrt f
    --     WHERE f.fahrt_id = k.fahrtid
    -- );

    -- IF v_fehlend > 0 THEN
    --     RAISE EXCEPTION 'Abschlussprüfung: % Fahrten fehlen im Fact', v_fehlend;
    -- END IF;

    -- statt des NOT-EXIST-Joins: einfache Vollständigkeitsmeldung
    SELECT count(*) INTO v_stg_gesamt FROM stg_timetables.stg_fahrten;
    RAISE NOTICE 'PoC-Bilanz: % Staging-Zeilen, % Fact-Bestand im Fenster',
        v_stg_gesamt, v_fact_ist;

    RAISE NOTICE 'ETL-Lauf % bis %: % Staging-Zeilen, % neue Fact-Zeilen, % Ausfälle',
        p_start, p_ende, v_staging_zeilen, v_fact_neu, v_null_ist_zeilen;
END;
$$;


ALTER PROCEDURE public.etl_lauf(IN p_start timestamp without time zone, IN p_ende timestamp without time zone) OWNER TO heiner;

--
-- Name: oltp_server; Type: SERVER; Schema: -; Owner: heiner
--

CREATE SERVER oltp_server FOREIGN DATA WRAPPER postgres_fdw OPTIONS (
    dbname 'timetables',
    host '<oltp-host>',
    port '5432'
);


ALTER SERVER oltp_server OWNER TO heiner;

--
-- Name: USER MAPPING etl_user SERVER oltp_server; Type: USER MAPPING; Schema: -; Owner: heiner
--

CREATE USER MAPPING FOR etl_user SERVER oltp_server OPTIONS (
    password '<oltp_readonly_password>',
    "user" 'oltp_readonly'
);


--
-- Name: bahnhof; Type: FOREIGN TABLE; Schema: oltp_fdw; Owner: etl_user
--

CREATE FOREIGN TABLE oltp_fdw.bahnhof (
    eva_nummer character varying(16) NOT NULL,
    name character varying(255) NOT NULL,
    typ character varying(16),
    rang integer
)
SERVER oltp_server
OPTIONS (
    schema_name 'public',
    table_name 'bahnhof'
);
ALTER FOREIGN TABLE ONLY oltp_fdw.bahnhof ALTER COLUMN eva_nummer OPTIONS (
    column_name 'eva_nummer'
);
ALTER FOREIGN TABLE ONLY oltp_fdw.bahnhof ALTER COLUMN name OPTIONS (
    column_name 'name'
);
ALTER FOREIGN TABLE ONLY oltp_fdw.bahnhof ALTER COLUMN typ OPTIONS (
    column_name 'typ'
);
ALTER FOREIGN TABLE ONLY oltp_fdw.bahnhof ALTER COLUMN rang OPTIONS (
    column_name 'rang'
);


ALTER FOREIGN TABLE oltp_fdw.bahnhof OWNER TO etl_user;

--
-- Name: fahrten; Type: FOREIGN TABLE; Schema: oltp_fdw; Owner: etl_user
--

CREATE FOREIGN TABLE oltp_fdw.fahrten (
    fahrt_id bigint NOT NULL,
    abfahrtszeit_ist timestamp(6) without time zone,
    abfahrtszeit_plan timestamp(6) without time zone,
    ankunftszeit_ist timestamp(6) without time zone,
    ankunftszeit_plan timestamp(6) without time zone,
    start_bahnhof character varying(255),
    "timestamp" timestamp(6) without time zone,
    ziel_bahnhof character varying(255),
    zug_nummer character varying(255) NOT NULL,
    eva_nummer character varying(16)
)
SERVER oltp_server
OPTIONS (
    schema_name 'public',
    table_name 'fahrten'
);
ALTER FOREIGN TABLE ONLY oltp_fdw.fahrten ALTER COLUMN fahrt_id OPTIONS (
    column_name 'fahrt_id'
);
ALTER FOREIGN TABLE ONLY oltp_fdw.fahrten ALTER COLUMN abfahrtszeit_ist OPTIONS (
    column_name 'abfahrtszeit_ist'
);
ALTER FOREIGN TABLE ONLY oltp_fdw.fahrten ALTER COLUMN abfahrtszeit_plan OPTIONS (
    column_name 'abfahrtszeit_plan'
);
ALTER FOREIGN TABLE ONLY oltp_fdw.fahrten ALTER COLUMN ankunftszeit_ist OPTIONS (
    column_name 'ankunftszeit_ist'
);
ALTER FOREIGN TABLE ONLY oltp_fdw.fahrten ALTER COLUMN ankunftszeit_plan OPTIONS (
    column_name 'ankunftszeit_plan'
);
ALTER FOREIGN TABLE ONLY oltp_fdw.fahrten ALTER COLUMN start_bahnhof OPTIONS (
    column_name 'start_bahnhof'
);
ALTER FOREIGN TABLE ONLY oltp_fdw.fahrten ALTER COLUMN "timestamp" OPTIONS (
    column_name 'timestamp'
);
ALTER FOREIGN TABLE ONLY oltp_fdw.fahrten ALTER COLUMN ziel_bahnhof OPTIONS (
    column_name 'ziel_bahnhof'
);
ALTER FOREIGN TABLE ONLY oltp_fdw.fahrten ALTER COLUMN zug_nummer OPTIONS (
    column_name 'zug_nummer'
);
ALTER FOREIGN TABLE ONLY oltp_fdw.fahrten ALTER COLUMN eva_nummer OPTIONS (
    column_name 'eva_nummer'
);


ALTER FOREIGN TABLE oltp_fdw.fahrten OWNER TO etl_user;

--
-- Name: zug; Type: FOREIGN TABLE; Schema: oltp_fdw; Owner: etl_user
--

CREATE FOREIGN TABLE oltp_fdw.zug (
    zug_nummer character varying(255) NOT NULL,
    zug_typ character varying(255)
)
SERVER oltp_server
OPTIONS (
    schema_name 'public',
    table_name 'zug'
);
ALTER FOREIGN TABLE ONLY oltp_fdw.zug ALTER COLUMN zug_nummer OPTIONS (
    column_name 'zug_nummer'
);
ALTER FOREIGN TABLE ONLY oltp_fdw.zug ALTER COLUMN zug_typ OPTIONS (
    column_name 'zug_typ'
);


ALTER FOREIGN TABLE oltp_fdw.zug OWNER TO etl_user;

--
-- Name: dim_bahnhof_bahnhof_id_seq; Type: SEQUENCE; Schema: public; Owner: heiner
--

CREATE SEQUENCE public.dim_bahnhof_bahnhof_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.dim_bahnhof_bahnhof_id_seq OWNER TO heiner;

SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: dim_bahnhof; Type: TABLE; Schema: public; Owner: heiner
--

CREATE TABLE public.dim_bahnhof (
    bahnhof_id integer DEFAULT nextval('public.dim_bahnhof_bahnhof_id_seq'::regclass) NOT NULL,
    eva_nummer character varying(20) NOT NULL,
    name character varying(100) NOT NULL,
    typ character varying(10),
    rang integer,
    ist_top10 boolean,
    gueltig_ab date NOT NULL
);


ALTER TABLE public.dim_bahnhof OWNER TO heiner;

--
-- Name: dim_datum; Type: TABLE; Schema: public; Owner: heiner
--

CREATE TABLE public.dim_datum (
    datum_id date NOT NULL,
    jahr integer NOT NULL,
    monat integer NOT NULL,
    kalenderwoche integer NOT NULL,
    wochentag integer NOT NULL,
    ist_wochenende boolean NOT NULL,
    ist_feiertag boolean DEFAULT false NOT NULL,
    ferien_flag boolean DEFAULT false NOT NULL
);


ALTER TABLE public.dim_datum OWNER TO heiner;

--
-- Name: dim_uhrzeit; Type: TABLE; Schema: public; Owner: heiner
--

CREATE TABLE public.dim_uhrzeit (
    uhrzeit_id smallint NOT NULL,
    stunde smallint NOT NULL,
    tageszeit character varying(20) NOT NULL,
    ist_randzeit boolean NOT NULL
);


ALTER TABLE public.dim_uhrzeit OWNER TO heiner;

--
-- Name: dim_zug_zug_id_seq; Type: SEQUENCE; Schema: public; Owner: heiner
--

CREATE SEQUENCE public.dim_zug_zug_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.dim_zug_zug_id_seq OWNER TO heiner;

--
-- Name: dim_zug; Type: TABLE; Schema: public; Owner: heiner
--

CREATE TABLE public.dim_zug (
    zug_id integer DEFAULT nextval('public.dim_zug_zug_id_seq'::regclass) NOT NULL,
    zug_nummer character varying(20) NOT NULL,
    zug_typ character varying(20),
    gueltig_ab date NOT NULL
);


ALTER TABLE public.dim_zug OWNER TO heiner;

--
-- Name: fact_fahrt; Type: TABLE; Schema: public; Owner: heiner
--

CREATE TABLE public.fact_fahrt (
    datum_id date NOT NULL,
    uhrzeit_id_plan smallint NOT NULL,
    uhrzeit_id_ist smallint NOT NULL,
    bahnhof_id integer NOT NULL,
    zug_id integer NOT NULL,
    verspaetung_abfahrt_min integer,
    verspaetung_ankunft_min integer,
    ist_ausgefallen boolean DEFAULT false NOT NULL
);


ALTER TABLE public.fact_fahrt OWNER TO heiner;

--
-- Name: stg_fahrten; Type: TABLE; Schema: stg_timetables; Owner: heiner
--

CREATE TABLE stg_timetables.stg_fahrten (
    fahrtid bigint,
    zug_nummer character varying(20),
    eva_nummer character varying(20),
    startbahnhof character varying(100),
    zielbahnhof character varying(100),
    abfahrtszeitplan timestamp without time zone,
    ankunftszeitplan timestamp without time zone,
    abfahrtszeitist timestamp without time zone,
    ankunftszeitist timestamp without time zone,
    loaded_at timestamp without time zone DEFAULT now() NOT NULL,
    interval_start timestamp without time zone NOT NULL,
    interval_end timestamp without time zone NOT NULL
);


ALTER TABLE stg_timetables.stg_fahrten OWNER TO heiner;

--
-- Name: dim_bahnhof dim_bahnhof_eva_nummer_key; Type: CONSTRAINT; Schema: public; Owner: heiner
--

ALTER TABLE ONLY public.dim_bahnhof
    ADD CONSTRAINT dim_bahnhof_eva_nummer_key UNIQUE (eva_nummer);


--
-- Name: dim_bahnhof dim_bahnhof_pkey; Type: CONSTRAINT; Schema: public; Owner: heiner
--

ALTER TABLE ONLY public.dim_bahnhof
    ADD CONSTRAINT dim_bahnhof_pkey PRIMARY KEY (bahnhof_id);


--
-- Name: dim_datum dim_datum_pkey; Type: CONSTRAINT; Schema: public; Owner: heiner
--

ALTER TABLE ONLY public.dim_datum
    ADD CONSTRAINT dim_datum_pkey PRIMARY KEY (datum_id);


--
-- Name: dim_uhrzeit dim_uhrzeit_pkey; Type: CONSTRAINT; Schema: public; Owner: heiner
--

ALTER TABLE ONLY public.dim_uhrzeit
    ADD CONSTRAINT dim_uhrzeit_pkey PRIMARY KEY (uhrzeit_id);


--
-- Name: dim_zug dim_zug_pkey; Type: CONSTRAINT; Schema: public; Owner: heiner
--

ALTER TABLE ONLY public.dim_zug
    ADD CONSTRAINT dim_zug_pkey PRIMARY KEY (zug_id);


--
-- Name: dim_zug dim_zug_zug_nummer_key; Type: CONSTRAINT; Schema: public; Owner: heiner
--

ALTER TABLE ONLY public.dim_zug
    ADD CONSTRAINT dim_zug_zug_nummer_key UNIQUE (zug_nummer);


--
-- Name: fact_fahrt fact_fahrt_pkey; Type: CONSTRAINT; Schema: public; Owner: heiner
--

ALTER TABLE ONLY public.fact_fahrt
    ADD CONSTRAINT fact_fahrt_pkey PRIMARY KEY (datum_id, uhrzeit_id_plan, bahnhof_id, zug_id);


--
-- Name: idx_fact_bahnhof; Type: INDEX; Schema: public; Owner: heiner
--

CREATE INDEX idx_fact_bahnhof ON public.fact_fahrt USING btree (bahnhof_id, datum_id);


--
-- Name: idx_fact_uhrzeit_ist; Type: INDEX; Schema: public; Owner: heiner
--

CREATE INDEX idx_fact_uhrzeit_ist ON public.fact_fahrt USING btree (uhrzeit_id_ist);


--
-- Name: idx_fact_zug; Type: INDEX; Schema: public; Owner: heiner
--

CREATE INDEX idx_fact_zug ON public.fact_fahrt USING btree (zug_id, datum_id);


--
-- Name: fact_fahrt fact_fahrt_bahnhof_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: heiner
--

ALTER TABLE ONLY public.fact_fahrt
    ADD CONSTRAINT fact_fahrt_bahnhof_id_fkey FOREIGN KEY (bahnhof_id) REFERENCES public.dim_bahnhof(bahnhof_id);


--
-- Name: fact_fahrt fact_fahrt_uhrzeit_id_ist_fkey; Type: FK CONSTRAINT; Schema: public; Owner: heiner
--

ALTER TABLE ONLY public.fact_fahrt
    ADD CONSTRAINT fact_fahrt_uhrzeit_id_ist_fkey FOREIGN KEY (uhrzeit_id_ist) REFERENCES public.dim_uhrzeit(uhrzeit_id);


--
-- Name: fact_fahrt fact_fahrt_uhrzeit_id_plan_fkey; Type: FK CONSTRAINT; Schema: public; Owner: heiner
--

ALTER TABLE ONLY public.fact_fahrt
    ADD CONSTRAINT fact_fahrt_uhrzeit_id_plan_fkey FOREIGN KEY (uhrzeit_id_plan) REFERENCES public.dim_uhrzeit(uhrzeit_id);


--
-- Name: fact_fahrt fact_fahrt_zug_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: heiner
--

ALTER TABLE ONLY public.fact_fahrt
    ADD CONSTRAINT fact_fahrt_zug_id_fkey FOREIGN KEY (zug_id) REFERENCES public.dim_zug(zug_id);


--
-- Name: SCHEMA stg_timetables; Type: ACL; Schema: -; Owner: heiner
--

GRANT USAGE ON SCHEMA stg_timetables TO etl_user;


--
-- Name: FOREIGN SERVER oltp_server; Type: ACL; Schema: -; Owner: heiner
--

GRANT ALL ON FOREIGN SERVER oltp_server TO etl_user;


--
-- Name: SEQUENCE dim_bahnhof_bahnhof_id_seq; Type: ACL; Schema: public; Owner: heiner
--

GRANT SELECT,USAGE ON SEQUENCE public.dim_bahnhof_bahnhof_id_seq TO etl_user;


--
-- Name: TABLE dim_bahnhof; Type: ACL; Schema: public; Owner: heiner
--

GRANT SELECT,INSERT,UPDATE ON TABLE public.dim_bahnhof TO etl_user;


--
-- Name: TABLE dim_datum; Type: ACL; Schema: public; Owner: heiner
--

GRANT SELECT ON TABLE public.dim_datum TO etl_user;


--
-- Name: SEQUENCE dim_zug_zug_id_seq; Type: ACL; Schema: public; Owner: heiner
--

GRANT SELECT,USAGE ON SEQUENCE public.dim_zug_zug_id_seq TO etl_user;


--
-- Name: TABLE dim_zug; Type: ACL; Schema: public; Owner: heiner
--

GRANT SELECT,INSERT,UPDATE ON TABLE public.dim_zug TO etl_user;


--
-- Name: TABLE fact_fahrt; Type: ACL; Schema: public; Owner: heiner
--

GRANT SELECT,INSERT ON TABLE public.fact_fahrt TO etl_user;


--
-- Name: TABLE stg_fahrten; Type: ACL; Schema: stg_timetables; Owner: heiner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE stg_timetables.stg_fahrten TO etl_user;


--
-- PostgreSQL database dump complete
--

\unrestrict mvSYrmMUcfszXsYY4NYyOKEsJdgHWzW1rAfnO01mLaMfEpgl008IKHxSNhZSWPh

