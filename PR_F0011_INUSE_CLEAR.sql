-- ============================================================================
-- 프로시져 : PR_F0011_INUSE_CLEAR
-- 내    용 : JDE 배치헤더(F0011) 사용중(ICIST='U') 자료 정리
-- 대    상 : Oracle Database 19c / SQL*Plus, SQL Developer
-- 작 성 일 : 2026/12/01
-- 파일 인코딩 : UTF-8 (SQL*Plus는 NLS_LANG=KOREAN_KOREA.AL32UTF8 설정 후 실행)
-- ============================================================================
SET DEFINE OFF
SET SERVEROUTPUT ON SIZE UNLIMITED
WHENEVER SQLERROR EXIT FAILURE

-- 설치 스키마 : CRPDTA 또는 PRODDTA 사용자로 접속하여 각각 설치
-- 다른 계정으로 설치하면 아래처럼 먼저 지정 (주석 해제)
-- ALTER SESSION SET CURRENT_SCHEMA = CRPDTA;

-- ----------------------------------------------------------------------------
-- [1] 사용 컬럼 존재 확인 : 없는 컬럼이 있으면 설치 중단
-- ----------------------------------------------------------------------------
DECLARE
  v_missing VARCHAR2(4000);
BEGIN
  SELECT LISTAGG(x.tab || '.' || x.col, ', ') WITHIN GROUP (ORDER BY x.tab, x.col)
    INTO v_missing
    FROM (SELECT REGEXP_SUBSTR(COLUMN_VALUE, '[^.]+', 1, 1) tab,
                 REGEXP_SUBSTR(COLUMN_VALUE, '[^.]+', 1, 2) col
            FROM TABLE(SYS.ODCIVARCHAR2LIST(
                 'F0011.ICICUT',   'F0011.ICICU',    'F0011.ICIST',    'F0011.ICDICJ',
                 'F0009.GCIARG',   'F0009.GCIARP',   'F0009.GCIARR',
                 'F0411.RPICUT',   'F0411.RPICU',    'F0411.RPPOST',
                 'F0413.RMICUT',   'F0413.RMICU',    'F0413.RMPYID',
                 'F0414.RNPYID',   'F0414.RNPOST',
                 'F0911.GLICUT',   'F0911.GLICU',    'F0911.GLPOST',
                 'F03B11.RPICUT',  'F03B11.RPICU',   'F03B11.RPPOST',
                 'F03B112.RWICUT', 'F03B112.RWICU',  'F03B112.RWPOST',
                 'F03B14.RZICUT',  'F03B14.RZICU',   'F03B14.RZPOST'))) x
   WHERE NOT EXISTS (SELECT 1
                       FROM ALL_TAB_COLUMNS c
                      WHERE c.OWNER       = SYS_CONTEXT('USERENV', 'CURRENT_SCHEMA')
                        AND c.TABLE_NAME  = x.tab
                        AND c.COLUMN_NAME = x.col);

  IF v_missing IS NOT NULL THEN
    RAISE_APPLICATION_ERROR(-20000,
      SYS_CONTEXT('USERENV', 'CURRENT_SCHEMA') || ' 스키마에 컬럼이 없음: ' || v_missing);
  END IF;
  DBMS_OUTPUT.PUT_LINE('컬럼 확인 완료 : ' || SYS_CONTEXT('USERENV', 'CURRENT_SCHEMA'));
END;
/

-- ----------------------------------------------------------------------------
-- [2] 프로시져 생성
-- ----------------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE PR_F0011_INUSE_CLEAR
( p_mode IN VARCHAR2          -- 'P' : 미리보기(변경 없음), 'R' : 실제 반영
)
AUTHID DEFINER
IS
  -- 백업 테이블명 : F0011_BK_날자_시간 (요구사항 12, 12-1)
  c_bk_date_fmt CONSTANT VARCHAR2(10) := 'YYYYMMDD';
  c_bk_time_fmt CONSTANT VARCHAR2(10) := 'HH24MI"00"'; -- 시분 + 00 (12시 1분 -> 120100)

  -- 처리 구분
  c_delete  CONSTANT VARCHAR2(10) := 'DELETE';
  c_update  CONSTANT VARCHAR2(10) := 'UPDATE';
  c_skip    CONSTANT VARCHAR2(10) := 'SKIP';
  c_error   CONSTANT VARCHAR2(10) := 'VIOLATION';

  v_mode    VARCHAR2(10);
  v_now     DATE := SYSDATE;                            -- 한국일자 기준 (4-1)
  v_today   NUMBER;                                     -- JDE 쥴리안 날자(CYYDDD)
  v_bk_tab  VARCHAR2(30);
  v_src     VARCHAR2(200);
  v_where   VARCHAR2(200);
  v_cur     SYS_REFCURSOR;

  -- 배치헤더 (테이블과 같은 타입을 써야 NCHAR 공백 채움 비교가 맞음)
  v_cut     F0011.ICICUT%TYPE;
  v_icu     F0011.ICICU%TYPE;
  v_dicj    F0011.ICDICJ%TYPE;
  v_type    VARCHAR2(10);
  v_rid     ROWID;

  -- 기본 배치상태 값 (5, 5-1)
  v_f0009   PLS_INTEGER;
  v_def_gl  VARCHAR2(1);
  v_def_ap  VARCHAR2(1);
  v_def_ar  VARCHAR2(1);

  -- 배치별 판정 결과
  v_action  VARCHAR2(10);
  v_status  VARCHAR2(1);
  v_reason  VARCHAR2(200);
  v_cnt     PLS_INTEGER;
  v_open    PLS_INTEGER;
  v_pay     PLS_INTEGER;
  v_nodtl   PLS_INTEGER;
  v_popen   PLS_INTEGER;

  -- 집계
  v_tot PLS_INTEGER := 0;
  v_del PLS_INTEGER := 0;
  v_upd PLS_INTEGER := 0;
  v_skp PLS_INTEGER := 0;
  v_err PLS_INTEGER := 0;

  FUNCTION fmt_num(p_n IN NUMBER) RETURN VARCHAR2 IS
  BEGIN
    RETURN TO_CHAR(p_n, 'FM999,999,999,990');
  END fmt_num;

  FUNCTION fmt_date(p_jul IN NUMBER) RETURN VARCHAR2 IS
  BEGIN
    RETURN TO_CHAR(TO_DATE(TO_CHAR(p_jul + 1900000), 'YYYYDDD'), 'YYYY/MM/DD');
  EXCEPTION
    WHEN OTHERS THEN
      RETURN TO_CHAR(p_jul);                            -- 0 등 날자가 아닌 값
  END fmt_date;

  -- 계정원장(F0911) 건수, 전기항목이 'P'가 아닌 건수
  PROCEDURE count_f0911(p_cnt OUT PLS_INTEGER, p_open OUT PLS_INTEGER) IS
  BEGIN
    SELECT COUNT(*), COUNT(CASE WHEN t.GLPOST = 'P' THEN NULL ELSE 1 END)
      INTO p_cnt, p_open
      FROM F0911 t
     WHERE t.GLICUT = v_cut
       AND t.GLICU  = v_icu;
  END count_f0911;

  -- 매입원장(F0411) 건수, 전기항목이 'D'가 아닌 건수
  PROCEDURE count_f0411(p_cnt OUT PLS_INTEGER, p_open OUT PLS_INTEGER) IS
  BEGIN
    SELECT COUNT(*), COUNT(CASE WHEN t.RPPOST = 'D' THEN NULL ELSE 1 END)
      INTO p_cnt, p_open
      FROM F0411 t
     WHERE t.RPICUT = v_cut
       AND t.RPICU  = v_icu;
  END count_f0411;

  -- 지급헤더(F0413) 건수, 상세(F0414) 없는 헤더 건수, 상세 중 'D'가 아닌 건수
  PROCEDURE count_payment
  ( p_pay OUT PLS_INTEGER, p_nodtl OUT PLS_INTEGER, p_open OUT PLS_INTEGER ) IS
  BEGIN
    SELECT COUNT(*)
      INTO p_pay
      FROM F0413 h
     WHERE h.RMICUT = v_cut
       AND h.RMICU  = v_icu;

    SELECT COUNT(*)
      INTO p_nodtl
      FROM F0413 h
     WHERE h.RMICUT = v_cut
       AND h.RMICU  = v_icu
       AND NOT EXISTS (SELECT 1
                         FROM F0414 d
                        WHERE d.RNPYID = h.RMPYID);

    SELECT COUNT(*)
      INTO p_open
      FROM F0413 h
      JOIN F0414 d
        ON d.RNPYID = h.RMPYID
     WHERE h.RMICUT = v_cut
       AND h.RMICU  = v_icu
       AND (d.RNPOST <> 'D' OR d.RNPOST IS NULL);
  END count_payment;

  -- 매출원장(F03B11) + 채권개정원장(F03B112) 합산
  PROCEDURE count_invoice(p_cnt OUT PLS_INTEGER, p_open OUT PLS_INTEGER) IS
  BEGIN
    SELECT COUNT(*), COUNT(CASE WHEN x.POST = 'D' THEN NULL ELSE 1 END)
      INTO p_cnt, p_open
      FROM (SELECT t.RPPOST AS POST
              FROM F03B11 t
             WHERE t.RPICUT = v_cut
               AND t.RPICU  = v_icu
            UNION ALL
            SELECT r.RWPOST AS POST
              FROM F03B112 r
             WHERE r.RWICUT = v_cut
               AND r.RWICU  = v_icu) x;
  END count_invoice;

  -- 입금상세(F03B14) 건수, 전기항목이 'D'가 아닌 건수
  PROCEDURE count_receipt(p_cnt OUT PLS_INTEGER, p_open OUT PLS_INTEGER) IS
  BEGIN
    SELECT COUNT(*), COUNT(CASE WHEN t.RZPOST = 'D' THEN NULL ELSE 1 END)
      INTO p_cnt, p_open
      FROM F03B14 t
     WHERE t.RZICUT = v_cut
       AND t.RZICU  = v_icu;
  END count_receipt;

  -- 판정 결과 설정
  PROCEDURE set_result
  ( p_action IN VARCHAR2, p_status IN VARCHAR2, p_reason IN VARCHAR2 ) IS
  BEGIN
    v_action := p_action;
    v_status := p_status;
    v_reason := p_reason;
  END set_result;

  -- 원장이 있을 때의 상태 판정 : 미전기 0건이면 'D', 아니면 기본값
  PROCEDURE set_status(p_open IN PLS_INTEGER, p_default IN VARCHAR2) IS
  BEGIN
    IF p_open = 0 THEN
      set_result(c_update, 'D', '모두 전기됨');
    ELSE
      set_result(c_update, p_default, '미전기 ' || fmt_num(p_open) || '건');
    END IF;
  END set_status;

  -- 원장이 없으면 삭제, 있으면 상태 판정
  PROCEDURE decide
  ( p_cnt IN PLS_INTEGER, p_open IN PLS_INTEGER, p_default IN VARCHAR2 ) IS
  BEGIN
    IF p_cnt = 0 THEN
      set_result(c_delete, NULL, '원장 자료 없음');
    ELSE
      set_status(p_open, p_default);
    END IF;
  END decide;

  -- 매입 원장이 없을 때 : F0911이 있으면 무결성 위반, 없으면 삭제 (6-1-1)
  PROCEDURE decide_no_voucher IS
    v_gl_cnt  PLS_INTEGER;
    v_gl_open PLS_INTEGER;
  BEGIN
    count_f0911(v_gl_cnt, v_gl_open);
    IF v_gl_cnt > 0 THEN
      set_result(c_error, NULL, '원장 없음, F0911 ' || fmt_num(v_gl_cnt) || '건 존재');
    ELSE
      set_result(c_delete, NULL, '원장 자료 없음');
    END IF;
  END decide_no_voucher;

BEGIN
  DBMS_OUTPUT.ENABLE(NULL);

  -- 실행 구분 확인
  v_mode := SUBSTR(UPPER(TRIM(p_mode)), 1, 10);
  IF v_mode IS NULL OR v_mode NOT IN ('P', 'R') THEN
    RAISE_APPLICATION_ERROR(-20001,
      'p_mode는 P(미리보기) 또는 R(실제 반영)이어야 합니다.');
  END IF;

  -- 4. 시스템 날자 -> JDE 쥴리안 날자 (예: 2026/12/01 -> 126335)
  v_today := TO_NUMBER(TO_CHAR(v_now, 'YYYYDDD')) - 1900000;

  -- 5. JDE Constants : 1건이 아니면 작업 중지 (5-2)
  SELECT COUNT(*),
         CASE WHEN MAX(t.GCIARG) = 'Y' THEN ' ' ELSE 'A' END,
         CASE WHEN MAX(t.GCIARP) = 'Y' THEN ' ' ELSE 'A' END,
         CASE WHEN MAX(t.GCIARR) = 'Y' THEN ' ' ELSE 'A' END
    INTO v_f0009, v_def_gl, v_def_ap, v_def_ar
    FROM F0009 t;

  IF v_f0009 <> 1 THEN
    RAISE_APPLICATION_ERROR(-20002,
      'F0009 레코드가 ' || fmt_num(v_f0009) || '건이므로 작업을 중지합니다.');
  END IF;

  DBMS_OUTPUT.PUT_LINE('스키마 ' || SYS_CONTEXT('USERENV', 'CURRENT_SCHEMA')
    || ' / 실행구분 ' || v_mode
    || ' / 기준일 ' || TO_CHAR(v_now, 'YYYY/MM/DD') || ' (' || v_today || ')'
    || ' / 기본상태 GL[' || v_def_gl || '] AP[' || v_def_ap || '] AR[' || v_def_ar || ']');

  -- 1. 대상 : 배치상태 'U' 이고 배치일자가 오늘보다 작은 자료
  v_where := ' WHERE ICIST = ''U'' AND ICDICJ < ' || TO_CHAR(v_today);
  v_src   := 'F0011' || v_where;

  -- 12. 변경 전 자료 백업 (DDL이므로 자동 COMMIT됨)
  IF v_mode = 'R' THEN
    EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM ' || v_src INTO v_cnt;
    IF v_cnt = 0 THEN
      DBMS_OUTPUT.PUT_LINE('대상 자료가 없어 백업 테이블을 만들지 않고 종료합니다.');
      RETURN;
    END IF;
    v_bk_tab := 'F0011_BK_' || TO_CHAR(v_now, c_bk_date_fmt)
                     || '_' || TO_CHAR(v_now, c_bk_time_fmt);
    EXECUTE IMMEDIATE 'CREATE TABLE ' || v_bk_tab || ' AS SELECT * FROM ' || v_src;
    DBMS_OUTPUT.PUT_LINE('백업 테이블 ' || SYS_CONTEXT('USERENV', 'CURRENT_SCHEMA')
      || '.' || v_bk_tab);
    v_src := v_bk_tab;                                  -- 백업된 자료만 처리
  END IF;

  -- 2. 배치일자, 배치유형, 배치번호순 처리
  OPEN v_cur FOR 'SELECT ICDICJ, ICICUT, ICICU FROM ' || v_src
              || ' ORDER BY ICDICJ, ICICUT, ICICU';
  LOOP
    FETCH v_cur INTO v_dicj, v_cut, v_icu;
    EXIT WHEN v_cur%NOTFOUND;

    v_tot  := v_tot + 1;
    v_type := TRIM(v_cut);
    v_rid  := NULL;
    set_result(c_skip, NULL, NULL);

    -- 실제 반영 시 헤더를 잠그고 대상 조건을 다시 확인
    IF v_mode = 'R' THEN
      BEGIN
        SELECT t.ROWID
          INTO v_rid
          FROM F0011 t
         WHERE t.ICICUT = v_cut
           AND t.ICICU  = v_icu
           AND t.ICDICJ < v_today
           AND t.ICIST  = 'U'
           FOR UPDATE SKIP LOCKED;
      EXCEPTION
        WHEN NO_DATA_FOUND THEN
          v_rid := NULL;
      END;
    END IF;

    IF v_mode = 'R' AND v_rid IS NULL THEN
      set_result(c_skip, NULL, '다른 세션이 사용 중이거나 이미 변경됨');

    -- 6. 매입자료
    ELSIF v_type = 'V' THEN
      count_f0411(v_cnt, v_open);
      IF v_cnt = 0 THEN
        decide_no_voucher;
      ELSE
        set_status(v_open, v_def_ap);
      END IF;

    -- 7. 지급자료
    ELSIF v_type IN ('M', 'K') THEN
      count_payment(v_pay, v_nodtl, v_popen);
      IF v_nodtl > 0 THEN
        set_result(c_error, NULL, 'F0414 없는 F0413 ' || fmt_num(v_nodtl) || '건');
      ELSE
        decide(v_pay, v_popen, v_def_ap);
      END IF;

    -- 8. 계정자료 ('0'은 숫자, 'O'는 영문자)
    ELSIF v_type IN ('G', '0', 'N', 'O') THEN
      count_f0911(v_cnt, v_open);
      decide(v_cnt, v_open, v_def_gl);

    -- 9. 매출자료
    ELSIF v_type = 'IB' THEN
      count_invoice(v_cnt, v_open);
      decide(v_cnt, v_open, v_def_ar);

    -- 10. 입금자료
    ELSIF v_type IN ('RB', 'DB') THEN
      count_receipt(v_cnt, v_open);
      decide(v_cnt, v_open, v_def_ar);

    -- 11. 미적용 지급전표 : 매입(F0411)과 지급(F0413/F0414)을 함께 확인
    ELSIF v_type = 'W' THEN
      count_f0411(v_cnt, v_open);
      count_payment(v_pay, v_nodtl, v_popen);
      IF v_nodtl > 0 THEN
        set_result(c_error, NULL, 'F0414 없는 F0413 ' || fmt_num(v_nodtl) || '건');
      ELSIF v_cnt = 0 AND v_pay = 0 THEN
        decide_no_voucher;
      ELSIF v_cnt = 0 OR v_pay = 0 THEN
        set_result(c_error, NULL, 'F0411 ' || fmt_num(v_cnt)
                               || '건, F0413 ' || fmt_num(v_pay) || '건 : 한쪽만 존재');
      ELSE
        set_status(v_open + v_popen, v_def_ap);
      END IF;

    ELSE
      set_result(c_skip, NULL, '처리 대상이 아닌 배치유형');
    END IF;

    -- 반영
    IF v_action = c_delete THEN
      v_del := v_del + 1;
      IF v_mode = 'R' THEN
        DELETE FROM F0011 t WHERE t.ROWID = v_rid;
      END IF;
    ELSIF v_action = c_update THEN
      v_upd := v_upd + 1;
      IF v_mode = 'R' THEN
        UPDATE F0011 t SET t.ICIST = v_status WHERE t.ROWID = v_rid;
      END IF;
    ELSIF v_action = c_error THEN
      v_err := v_err + 1;
    ELSE
      v_skp := v_skp + 1;
    END IF;

    DBMS_OUTPUT.PUT_LINE(fmt_date(v_dicj)
      || ' | ' || RPAD(v_type, 2)
      || ' | ' || v_icu
      || ' | ' || RPAD(v_action, 9)
      || ' | ' || CASE WHEN v_action = c_update THEN 'U -> [' || v_status || ']' END
      || ' | ' || v_reason);
  END LOOP;
  CLOSE v_cur;

  IF v_mode = 'R' THEN
    COMMIT;
  END IF;

  DBMS_OUTPUT.PUT_LINE('합계 : 대상 ' || fmt_num(v_tot)
    || ' / 삭제 ' || fmt_num(v_del)
    || ' / 상태변경 ' || fmt_num(v_upd)
    || ' / 무결성위반 ' || fmt_num(v_err)
    || ' / 제외 ' || fmt_num(v_skp));
  IF v_mode = 'P' THEN
    DBMS_OUTPUT.PUT_LINE('미리보기이므로 변경된 자료가 없습니다.');
  END IF;

EXCEPTION
  WHEN OTHERS THEN
    IF v_mode = 'R' THEN
      ROLLBACK;                                         -- 전체 취소 (백업 테이블은 남음)
    END IF;
    IF v_cur%ISOPEN THEN
      CLOSE v_cur;
    END IF;
    DBMS_OUTPUT.PUT_LINE('오류 배치 : ' || v_type || ' / ' || v_icu
      || ' / 백업 테이블 ' || v_bk_tab);
    RAISE;
END PR_F0011_INUSE_CLEAR;
/

-- 컴파일 오류 확인 (조회 결과가 없어야 함)
SELECT LINE, POSITION, TEXT
  FROM ALL_ERRORS
 WHERE OWNER = SYS_CONTEXT('USERENV', 'CURRENT_SCHEMA')
   AND NAME  = 'PR_F0011_INUSE_CLEAR'
 ORDER BY SEQUENCE;

-- 컴파일 상태 확인 (STATUS가 VALID여야 함)
SELECT OWNER, OBJECT_NAME, STATUS
  FROM ALL_OBJECTS
 WHERE OWNER       = SYS_CONTEXT('USERENV', 'CURRENT_SCHEMA')
   AND OBJECT_NAME = 'PR_F0011_INUSE_CLEAR'
   AND OBJECT_TYPE = 'PROCEDURE';

WHENEVER SQLERROR CONTINUE
