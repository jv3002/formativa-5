/*==========================================================
  FUNCIÓN: FN_NOMBRE_ESPECIALIDAD
  Objetivo: Obtener el nombre de la especialidad médica
==========================================================*/
CREATE OR REPLACE FUNCTION FN_NOMBRE_ESPECIALIDAD (p_esp_id NUMBER)
RETURN VARCHAR2
IS
    v_nombre ESPECIALIDAD.NOMBRE%TYPE;
BEGIN
    -- Se obtiene el nombre de la especialidad según su ID
    SELECT nombre
    INTO v_nombre
    FROM especialidad
    WHERE esp_id = p_esp_id;

    RETURN v_nombre;
END;
/

/*==========================================================
  TYPE VARRAY_MULTAS
  Objetivo: Almacenar los valores de multa por especialidad
==========================================================*/
CREATE OR REPLACE TYPE VARRAY_MULTAS AS VARRAY(7) OF NUMBER;
/

/*==========================================================
  PACKAGE: PKG_MULTA_MOROSIDAD
  Objetivo: Contener variables públicas y función de descuento
==========================================================*/
CREATE OR REPLACE PACKAGE PKG_MULTA_MOROSIDAD AS

    -- Variable pública para almacenar el valor base de multa
    v_multa NUMBER;

    -- Variable pública para almacenar el valor de descuento aplicado
    v_descuento NUMBER;

    -- Función pública que obtiene el porcentaje de descuento
    FUNCTION fn_descuento_tercera_edad (p_edad NUMBER)
    RETURN NUMBER;

END PKG_MULTA_MOROSIDAD;
/

CREATE OR REPLACE PACKAGE BODY PKG_MULTA_MOROSIDAD AS

    FUNCTION fn_descuento_tercera_edad (p_edad NUMBER)
    RETURN NUMBER
    IS
        v_porcentaje NUMBER := 0;
    BEGIN
        -- Si el paciente tiene 70 años o más se busca descuento
        IF p_edad >= 70 THEN
            SELECT porcentaje_descto
            INTO v_porcentaje
            FROM porc_descto_3ra_edad
            WHERE p_edad BETWEEN anno_ini AND anno_ter;
        END IF;

        RETURN NVL(v_porcentaje,0);
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            RETURN 0;
    END;

END PKG_MULTA_MOROSIDAD;
/

/*==========================================================
  PROCEDIMIENTO: SP_GENERAR_PAGO_MOROSO
  Objetivo: Generar información de morosos del año anterior
==========================================================*/
CREATE OR REPLACE PROCEDURE SP_GENERAR_PAGO_MOROSO
IS
    -- Se define el año anterior dinámicamente
    v_ano_anterior NUMBER := EXTRACT(YEAR FROM SYSDATE) - 1;

    -- VARRAY que almacena las multas por especialidad
    v_multas VARRAY_MULTAS := VARRAY_MULTAS(1200,1300,1700,1900,1100,2000,2300);

    v_dias NUMBER;
    v_edad NUMBER;
    v_esp_id NUMBER;

BEGIN

    -- Se limpia la tabla antes de insertar nuevos datos
    EXECUTE IMMEDIATE 'TRUNCATE TABLE PAGO_MOROSO';

    -- Cursor implícito que obtiene pagos morosos del año anterior
    FOR r IN (
        SELECT a.ate_id,
               a.fecha_atencion,
               a.costo,
               a.pac_run,
               p.dv_run,
               p.pnombre,
               p.snombre,
               p.apaterno,
               p.amaterno,
               p.fecha_nacimiento,
               m.esp_id,
               pa.fecha_venc_pago,
               pa.fecha_pago
        FROM atencion a
        JOIN paciente p ON a.pac_run = p.pac_run
        JOIN medico m ON a.med_run = m.med_run
        JOIN pago_atencion pa ON a.ate_id = pa.ate_id
        WHERE EXTRACT(YEAR FROM pa.fecha_venc_pago) = v_ano_anterior
        AND pa.fecha_pago > pa.fecha_venc_pago
    )
    LOOP

        -- Cálculo de días de morosidad
        v_dias := r.fecha_pago - r.fecha_venc_pago;

        -- Cálculo de edad del paciente
        v_edad := FLOOR(MONTHS_BETWEEN(r.fecha_atencion, r.fecha_nacimiento)/12);

        -- Obtención del ID de especialidad
        v_esp_id := r.esp_id;

        -- Asignación de multa base según especialidad
        PKG_MULTA_MOROSIDAD.v_multa := v_multas(v_esp_id);

        -- Cálculo del valor total de multa
        PKG_MULTA_MOROSIDAD.v_multa := PKG_MULTA_MOROSIDAD.v_multa * v_dias;

        -- Obtención de porcentaje de descuento
        PKG_MULTA_MOROSIDAD.v_descuento :=
            PKG_MULTA_MOROSIDAD.fn_descuento_tercera_edad(v_edad);

        -- Aplicación del descuento si corresponde
        IF PKG_MULTA_MOROSIDAD.v_descuento > 0 THEN
            PKG_MULTA_MOROSIDAD.v_multa :=
                PKG_MULTA_MOROSIDAD.v_multa -
                (PKG_MULTA_MOROSIDAD.v_multa *
                PKG_MULTA_MOROSIDAD.v_descuento/100);
        END IF;

        -- Inserción en tabla PAGO_MOROSO
        INSERT INTO pago_moroso
        VALUES (
            r.pac_run,
            r.dv_run,
            r.pnombre || ' ' || r.snombre || ' ' ||
            r.apaterno || ' ' || r.amaterno,
            r.ate_id,
            r.fecha_venc_pago,
            r.fecha_pago,
            v_dias,
            FN_NOMBRE_ESPECIALIDAD(v_esp_id),
            r.costo,
            PKG_MULTA_MOROSIDAD.v_multa,
            CASE
                WHEN PKG_MULTA_MOROSIDAD.v_descuento > 0
                THEN 'Paciente con descuento tercera edad'
                ELSE 'Sin descuento'
            END
        );

    END LOOP;

END;
/

/*==========================================================
  TRIGGER: TRG_CONTROL_PAGO
  Objetivo: Validar que fecha_pago no sea menor a fecha_venc_pago
==========================================================*/
CREATE OR REPLACE TRIGGER TRG_CONTROL_PAGO
BEFORE INSERT OR UPDATE ON PAGO_ATENCION
FOR EACH ROW
BEGIN
    IF :NEW.fecha_pago < :NEW.fecha_venc_pago THEN
        RAISE_APPLICATION_ERROR(-20001,
        'La fecha de pago no puede ser menor a la fecha de vencimiento');
    END IF;
END;
/

-- Ejecución del procedimiento
BEGIN
    SP_GENERAR_PAGO_MOROSO;
END;
/